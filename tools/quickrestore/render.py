#!/usr/bin/env python3
"""Render the self-contained Windows PowerShell quick-restore script from flake inputs."""

import argparse
import base64
import json
from pathlib import Path
import re

REQUIRED_TOOLS = ("age", "sops", "rclone", "restic")
PLACEHOLDER_RE = re.compile(r"@[A-Z0-9_]+@")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


def validate_tool_pins(upstream):
    pins = upstream.get("windows-backup-tools")
    if not isinstance(pins, dict):
        raise ValueError("upstream.json is missing windows-backup-tools")
    validated = {}
    for name in REQUIRED_TOOLS:
        entry = pins.get(name)
        if not isinstance(entry, dict):
            raise ValueError(f"windows-backup-tools is missing {name}")
        version = entry.get("version")
        url = entry.get("url")
        sha256 = entry.get("sha256")
        if not isinstance(version, str) or not version:
            raise ValueError(f"{name}: missing version")
        if not isinstance(url, str) or not url.startswith("https://"):
            raise ValueError(f"{name}: url must be https://")
        if not isinstance(sha256, str) or not SHA256_RE.fullmatch(sha256):
            raise ValueError(f"{name}: sha256 must be 64 lowercase hex characters")
        for label, value in (("version", version), ("url", url)):
            if "'" in value or "\n" in value or "\r" in value:
                raise ValueError(f"{name}: unsafe character in {label}")
        validated[name] = {"version": version, "url": url, "sha256": sha256}
    return validated


def wrap_base64(raw_bytes, width=76):
    encoded = base64.b64encode(raw_bytes).decode("ascii")
    return "\n".join(encoded[i : i + width] for i in range(0, len(encoded), width))


def render_script(
    template_text,
    upstream,
    secrets_bytes,
    repository,
    linux_host,
    windows_host="sh1m3ji-windows",
    linux_source_path="/home/rin/Documents/osu",
):
    pins = validate_tool_pins(upstream)
    if not secrets_bytes or b"sops:" not in secrets_bytes or b"ENC[" not in secrets_bytes:
        raise ValueError("secrets.yaml must be a SOPS-encrypted file")
    for label, value in (
        ("repository", repository),
        ("linux_host", linux_host),
        ("windows_host", windows_host),
        ("linux_source_path", linux_source_path),
    ):
        if not isinstance(value, str) or not value or "'" in value or "\n" in value or "\r" in value:
            raise ValueError(f"invalid {label}: {value!r}")

    replacements = {
        "@REPOSITORY@": repository,
        "@LINUX_HOST@": linux_host,
        "@WINDOWS_HOST@": windows_host,
        "@LINUX_SOURCE_PATH@": linux_source_path,
        "@SECRETS_YAML_BASE64@": wrap_base64(secrets_bytes),
    }
    for name, entry in pins.items():
        prefix = name.upper()
        replacements[f"@{prefix}_VERSION@"] = entry["version"]
        replacements[f"@{prefix}_URL@"] = entry["url"]
        replacements[f"@{prefix}_SHA256@"] = entry["sha256"]

    rendered = template_text.lstrip("\ufeff")
    for token, value in replacements.items():
        if token not in rendered:
            raise ValueError(f"template is missing placeholder {token}")
        rendered = rendered.replace(token, value)

    leftover = sorted(set(PLACEHOLDER_RE.findall(rendered)))
    if leftover:
        raise ValueError(f"unreplaced placeholders in rendered script: {', '.join(leftover)}")
    return rendered


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--template", required=True, type=Path)
    parser.add_argument("--upstream", required=True, type=Path)
    parser.add_argument("--secrets", required=True, type=Path)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--linux-host", required=True)
    parser.add_argument("--windows-host", default="sh1m3ji-windows")
    parser.add_argument("--linux-source-path", default="/home/rin/Documents/osu")
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args(argv)

    rendered = render_script(
        template_text=args.template.read_text(encoding="utf-8"),
        upstream=json.loads(args.upstream.read_text(encoding="utf-8")),
        secrets_bytes=args.secrets.read_bytes(),
        repository=args.repository,
        linux_host=args.linux_host,
        windows_host=args.windows_host,
        linux_source_path=args.linux_source_path,
    )
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(rendered, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
