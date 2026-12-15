#!/usr/bin/env python3
"""Publish the rendered quickrestore PowerShell script to Cloudflare R2 and verify it."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from urllib.request import Request, urlopen

PUBLIC_BASE = "https://nixos.mewo.eu.org"
DEFAULT_KEY = "quickrestore"
CONTENT_TYPE = "text/plain; charset=utf-8"
CACHE_CONTROL = "public,max-age=60"

ENDPOINT_RE = re.compile(r"^https://[A-Za-z0-9.-]+\.r2\.cloudflarestorage\.com$")
BUCKET_RE = re.compile(r"^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$")
KEY_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/-]*$")


def resolve_configuration(environ):
    """Resolve R2 configuration from explicit environment variables."""
    names = ("R2_ENDPOINT", "R2_BUCKET", "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY")
    values = {name: (environ.get(name) or "").strip() for name in names}
    missing = [name for name, value in values.items() if not value]
    if missing:
        raise ValueError(
            "Missing R2 environment variables ("
            + ", ".join(missing)
            + "). Set them to upload, or pass --output FILE to export the rendered script."
        )

    endpoint = values["R2_ENDPOINT"].rstrip("/")
    bucket = values["R2_BUCKET"]
    if not ENDPOINT_RE.fullmatch(endpoint):
        raise ValueError("R2_ENDPOINT must be a valid Cloudflare R2 S3 HTTPS endpoint")
    if not BUCKET_RE.fullmatch(bucket):
        raise ValueError("Invalid R2 bucket name")
    return {
        "endpoint": endpoint,
        "bucket": bucket,
        "access_key_id": values["AWS_ACCESS_KEY_ID"],
        "secret_access_key": values["AWS_SECRET_ACCESS_KEY"],
    }


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def verify_download(url, expected_sha256):
    # Append a cache-busting query string? No: verify the exact URL the user will run.
    request = Request(url, headers={"User-Agent": "nixConfig-quickrestore-publisher", "Cache-Control": "no-cache"})
    with urlopen(request, timeout=60) as response:
        content_type = response.headers.get("Content-Type", "")
        if not content_type.lower().startswith("text/plain"):
            raise ValueError(
                f"Published URL returned Content-Type {content_type!r}; PowerShell irm requires text/plain"
            )
        body = response.read()
    actual = sha256_bytes(body)
    if actual != expected_sha256:
        raise ValueError(
            f"Published download hash mismatch (expected {expected_sha256}, got {actual}); "
            "edge cache may still be expiring (max-age=60s)"
        )


def publish(script_path, config, key=DEFAULT_KEY, public_base=PUBLIC_BASE, skip_verify=False):
    if not KEY_RE.fullmatch(key):
        raise ValueError(f"Invalid R2 object key: {key!r}")
    data = Path(script_path).read_bytes()
    expected_sha256 = sha256_bytes(data)

    upload_env = {
        k: v
        for k, v in os.environ.items()
        if k not in ("AWS_SESSION_TOKEN", "AWS_SECURITY_TOKEN", "AWS_PROFILE", "AWS_DEFAULT_PROFILE")
    }
    upload_env.update(
        AWS_ACCESS_KEY_ID=config["access_key_id"],
        AWS_SECRET_ACCESS_KEY=config["secret_access_key"],
        AWS_DEFAULT_REGION="auto",
        AWS_EC2_METADATA_DISABLED="true",
        AWS_REQUEST_CHECKSUM_CALCULATION="when_required",
        AWS_RESPONSE_CHECKSUM_VALIDATION="when_required",
    )

    subprocess.run(
        [
            "aws",
            "s3",
            "cp",
            str(script_path),
            f"s3://{config['bucket']}/{key}",
            "--endpoint-url",
            config["endpoint"],
            "--region",
            "auto",
            "--only-show-errors",
            "--content-type",
            CONTENT_TYPE,
            "--cache-control",
            CACHE_CONTROL,
        ],
        env=upload_env,
        check=True,
    )

    url = f"{public_base.rstrip('/')}/{key}"
    if not skip_verify:
        verify_download(url, expected_sha256)
    return url, expected_sha256


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--script",
        type=Path,
        default=Path(os.environ["SH1M3JI_QUICKRESTORE_SCRIPT"])
        if "SH1M3JI_QUICKRESTORE_SCRIPT" in os.environ
        else None,
        help="Path to rendered PowerShell script (default: from SH1M3JI_QUICKRESTORE_SCRIPT)",
    )
    parser.add_argument("--key", default=DEFAULT_KEY, help=f"R2 object key (default: {DEFAULT_KEY})")
    parser.add_argument("--public-base", default=PUBLIC_BASE, help=f"Public base URL (default: {PUBLIC_BASE})")
    parser.add_argument("--output", type=Path, help="Copy the rendered script to this path without uploading")
    parser.add_argument("--skip-verify", action="store_true", help="Skip live HTTP verification after upload")
    args = parser.parse_args(argv)

    if args.script is None or not args.script.is_file():
        parser.error("--script (or SH1M3JI_QUICKRESTORE_SCRIPT) must point to the rendered quickrestore script")

    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(args.script, args.output)
        print(f"Wrote rendered script to {args.output}")
        return 0

    try:
        config = resolve_configuration(os.environ)
        url, digest = publish(
            args.script,
            config,
            key=args.key,
            public_base=args.public_base,
            skip_verify=args.skip_verify,
        )
    except (ValueError, subprocess.CalledProcessError, OSError) as error:
        print(f"publish-quickrestore: {error}", file=sys.stderr)
        return 1

    print(f"Published {url}")
    print(f"SHA-256:  {digest}")
    print(f"Run on Windows PowerShell: irm {url} | iex")
    return 0


if __name__ == "__main__":
    sys.exit(main())
