import argparse
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tarfile
import zipfile


SSH_NAME = re.compile(r"[A-Za-z0-9_-]{1,72}(?:\.pub)?\Z")
PGP_NAME = re.compile(
    r"pubring\.(?:kbx|gpg)|trustdb\.gpg|public-keys\.d/pubring\.db(?:-wal)?|"
    r"private-keys-v1\.d/[0-9a-f]{40}\.key|openpgp-revocs\.d/[0-9a-f]{40}\.rev",
    re.I,
)
CODEX_NAME = re.compile(
    r"auth\.json|config\.toml|chatgpt\.config\.toml|modelapi\.config\.toml|"
    r"history\.jsonl|session_index\.jsonl|(?:memories|skills|plugins)/[A-Za-z0-9_./-]+",
)
CLAUDE_NAME = re.compile(
    r"\.credentials\.json|settings\.json|history\.jsonl|"
    r"(?:plugins|skills|projects)/[A-Za-z0-9_./-]+",
)
FLY_NAME = re.compile(r"config\.yml|state\.yml")
GIT_SETTINGS = (
    "user.name", "user.email", "user.signingkey",
    "commit.gpgsign", "tag.gpgsign", "gpg.format",
)
DEFAULT_USER_FOLDERS = ("Documents", "Downloads", "Videos")
KEY_ARCHIVE = Path("Documents/Backups/sh1m3ji-migration-keys.tar.age")
WINDOWS_RESERVED = re.compile(r"^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])$", re.I)


def windows_name(name):
    return (
        not name.endswith((".", " "))
        and not re.search(r'[<>:"/\\|?*\x00-\x1f\ud800-\udfff]', name)
        and not WINDOWS_RESERVED.fullmatch(name.split(".")[0].rstrip(" "))
        and len(name.encode("utf-16-le")) <= 510
    )


def translate_codex_config_for_windows(raw_bytes):
    text = raw_bytes.decode("utf-8", "ignore")
    text = text.replace('"/home/rin/', '"C:/Users/Rin/')
    text = text.replace('"/home/rin"', '"C:/Users/Rin"')
    text = re.sub(r'(?m)^command\s*=\s*"/nix/store/[^"]*blender-mcp"\s*\n?', "", text)
    return text.encode("utf-8")


def target_name(path):
    if path.startswith("home/rin/.codex/"):
        name = path.removeprefix("home/rin/.codex/")
        if CODEX_NAME.fullmatch(name) and not name.endswith(".lock"):
            return "codex/" + name
    if path.startswith("home/rin/.claude/"):
        name = path.removeprefix("home/rin/.claude/")
        if CLAUDE_NAME.fullmatch(name) and not name.endswith(".lock"):
            return "claude/" + name
    if path.startswith("home/rin/.fly/"):
        name = path.removeprefix("home/rin/.fly/")
        if FLY_NAME.fullmatch(name):
            return "fly/" + name
    if path == "run/secrets/rin/ssh/company":
        return "ssh/company"
    if path.startswith("home/rin/.ssh/"):
        name = path.removeprefix("home/rin/.ssh/")
        if SSH_NAME.fullmatch(name):
            return "ssh/" + name
    if path.startswith("home/rin/.gnupg/"):
        name = path.removeprefix("home/rin/.gnupg/")
        if name == "common.conf" or PGP_NAME.fullmatch(name):
            return "pgp/" + name
    return None


def git_identity():
    settings = {}
    for key in GIT_SETTINGS:
        result = subprocess.run(["git", "config", "--global", "--get", key],
                                capture_output=True, text=True)
        if result.returncode == 0:
            settings[key] = result.stdout.removesuffix("\n")
        elif result.returncode != 1:
            raise RuntimeError(f"Could not read the Git setting {key}.")
    if not {"user.name", "user.email"}.issubset(settings):
        raise RuntimeError("Set the Git user name and email on Linux before exporting.")
    return settings


def sanitize_entry(name, contents):
    if name.startswith("ssh/"):
        if name.endswith(".pub"):
            if not contents.startswith((b"ssh-", b"ecdsa-", b"sk-")):
                return None
        elif not re.match(br"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----", contents):
            return None
    if name == "pgp/common.conf":
        if b"use-keyboxd" not in contents.splitlines():
            return None
        contents = b"use-keyboxd\n"
    if name == "codex/config.toml":
        contents = translate_codex_config_for_windows(contents)
    return contents


def collect_local_dir(entries, base_dir, rel_prefix):
    if not base_dir.is_dir():
        return
    for item in sorted(base_dir.rglob("*")):
        if not item.is_file() or item.is_symlink():
            continue
        rel = f"{rel_prefix}/{item.relative_to(base_dir).as_posix()}"
        name = target_name(rel)
        if name is None or item.stat().st_size > 32 * 1024**2:
            continue
        sanitized = sanitize_entry(name, item.read_bytes())
        if sanitized is not None:
            entries[name] = sanitized


def add_bytes_to_tar(tar_stream, arcname, data):
    info = tarfile.TarInfo(name=arcname)
    info.size = len(data)
    info.mode = 0o600
    tar_stream.addfile(info, io.BytesIO(data))


def stream_portable_folder_to_tar(tar_stream, source, relative, excludes=()):
    if not source.is_dir():
        return
    children = sorted(source.iterdir())
    counts = {}
    for child in children:
        key = child.name.casefold()
        counts[key] = counts.get(key, 0) + 1
    for child in children:
        current = relative / child.name
        rel_posix = current.as_posix()
        if current == KEY_ARCHIVE or any(rel_posix == ex or rel_posix.startswith(ex + "/") for ex in excludes):
            continue
        if child.is_symlink():
            continue
        if not windows_name(child.name) or counts[child.name.casefold()] > 1:
            continue
        if child.is_dir():
            stream_portable_folder_to_tar(tar_stream, child, current, excludes)
        elif child.is_file():
            stat = child.stat()
            info = tarfile.TarInfo(name=f"folders/{rel_posix}")
            info.size = stat.st_size
            info.mtime = int(stat.st_mtime)
            info.mode = 0o644
            with child.open("rb") as f:
                tar_stream.addfile(info, f)


def write_encrypted_archive(entries, output, home_dir=None, folders=(), excludes=()):
    entries["git.json"] = json.dumps(git_identity(), ensure_ascii=False).encode("utf-8")
    output.parent.mkdir(parents=True, exist_ok=True)
    partial = output.with_name(output.name + ".partial")
    fd = os.open(partial, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(fd, "wb") as ciphertext:
            if output.exists():
                raise FileExistsError(f"Choose a new bundle path. {output} already exists.")
            print("Choose a passphrase for the encrypted Windows identity and folders payload.", flush=True)
            if output.name.endswith(".tar.age"):
                with subprocess.Popen(["age", "--passphrase"], stdin=subprocess.PIPE,
                                      stdout=ciphertext) as age_proc:
                    with age_proc.stdin, tarfile.open(fileobj=age_proc.stdin, mode="w|") as tar_stream:
                        for name in sorted(entries):
                            add_bytes_to_tar(tar_stream, name, entries[name])
                        for folder in folders:
                            stream_portable_folder_to_tar(tar_stream, home_dir / folder, Path(folder), excludes)
                    if age_proc.wait() != 0:
                        raise RuntimeError("age encryption failed.")
            else:
                payload = io.BytesIO()
                with zipfile.ZipFile(payload, "w", zipfile.ZIP_DEFLATED) as destination:
                    for name in sorted(entries):
                        destination.writestr(name, entries[name])
                subprocess.run(["age", "--passphrase"], input=payload.getvalue(),
                               stdout=ciphertext, check=True)
        partial.replace(output)
    finally:
        partial.unlink(missing_ok=True)


def export_identities(archive, age_key, output, home_dir=Path("/home/rin"), folders=(), excludes=()):
    entries = {}
    total_bytes = 0
    with subprocess.Popen(["age", "--decrypt", "--identity", str(age_key), str(archive)],
                          stdout=subprocess.PIPE) as process:
        with tarfile.open(fileobj=process.stdout, mode="r|*") as source:
            for member in source:
                name = target_name(member.name.removeprefix("./"))
                if not member.isfile() or name is None:
                    continue
                total_bytes += member.size
                if member.size > 32 * 1024**2 or total_bytes > 128 * 1024**2:
                    raise RuntimeError("The selected key material exceeds the migration size limit.")
                contents = sanitize_entry(name, source.extractfile(member).read())
                if contents is None:
                    continue
                if name in entries and entries[name] != contents:
                    raise RuntimeError("The migration archive contains conflicting identity files.")
                entries[name] = contents
        while process.stdout.read(65536):
            pass
        if process.wait():
            raise RuntimeError("The migration key archive could not be authenticated.")

    if home_dir and home_dir.is_dir():
        for folder in (".codex", ".claude", ".fly"):
            collect_local_dir(entries, home_dir / folder, f"home/rin/{folder}")

    if (
        "codex/auth.json" not in entries
        or not any(key.startswith("ssh/") and not key.endswith(".pub") for key in entries)
        or not any(key.startswith("pgp/private-keys-v1.d/") for key in entries)
    ):
        raise RuntimeError("The migration archive is missing Codex auth, SSH keys, or PGP keys.")
    write_encrypted_archive(entries, output, home_dir=home_dir, folders=folders, excludes=excludes)


def export_local_state(output, home_dir=Path("/home/rin"), extra_state_dir=None, folders=DEFAULT_USER_FOLDERS, excludes=()):
    entries = {}
    for folder in (".codex", ".claude", ".fly", ".ssh", ".gnupg"):
        collect_local_dir(entries, home_dir / folder, f"home/rin/{folder}")
    company_ssh = Path("/run/secrets/rin/ssh/company")
    if home_dir.resolve() == Path("/home/rin") and company_ssh.is_file():
        try:
            sanitized = sanitize_entry("ssh/company", company_ssh.read_bytes())
            if sanitized is not None:
                entries["ssh/company"] = sanitized
        except PermissionError:
            pass
    if extra_state_dir and extra_state_dir.is_dir():
        for folder in (".codex", ".claude", ".fly"):
            collect_local_dir(entries, extra_state_dir / folder, f"home/rin/{folder}")
    if not entries:
        raise RuntimeError("No local identity or CLI state files were found to export.")
    write_encrypted_archive(entries, output, home_dir=home_dir, folders=folders, excludes=excludes)


def main():
    parser = argparse.ArgumentParser(
        description="Create a single passphrase-encrypted Windows identity, CLI state, and user folders archive."
    )
    parser.add_argument(
        "output",
        nargs="?",
        type=Path,
        default=Path("migration-private/rin-identities.tar.age"),
        help="Destination .tar.age or .zip.age path (default: migration-private/rin-identities.tar.age)",
    )
    parser.add_argument("--home", type=Path, default=Path("/home/rin"), help="Source Linux home directory")
    parser.add_argument(
        "--folders",
        nargs="*",
        default=list(DEFAULT_USER_FOLDERS),
        help="User folders under --home to stream into the encrypted archive (default: Documents Downloads Videos)",
    )
    parser.add_argument(
        "--exclude",
        nargs="*",
        default=[],
        help="Relative folder paths (e.g. Documents/osu) to exclude from --folders",
    )
    parser.add_argument("--extra-state", type=Path, help="Optional extra state folder (e.g. Some States on UwU)")
    parser.add_argument("--archive", type=Path, help="Optional encrypted migration-keys.tar.age archive")
    parser.add_argument("--identity-age-key", type=Path, help="Age key for --archive")
    args = parser.parse_args()
    if not args.output.name.endswith((".tar.age", ".zip.age")):
        parser.error("the output filename must end in .tar.age or .zip.age")
    if args.output.name.endswith(".zip.age") and args.folders:
        parser.error("use a .tar.age filename for folder exports or pass --folders for identity-only ZIP")
    for folder in args.folders:
        source = (args.home / folder).resolve()
        if args.output.resolve().is_relative_to(source):
            parser.error("the output must be outside the folders being exported")
    if args.archive:
        if not args.identity_age_key:
            parser.error("--archive requires --identity-age-key")
        export_identities(args.archive, args.identity_age_key, args.output, args.home,
                          tuple(args.folders), tuple(args.exclude))
    else:
        export_local_state(args.output, args.home, args.extra_state, tuple(args.folders), tuple(args.exclude))
    print(f"Wrote passphrase-encrypted Windows state & folders bundle to {args.output}")


if __name__ == "__main__":
    main()
