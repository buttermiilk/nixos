#!/usr/bin/env python3
"""Move the portable part of sh1m3ji's state between NixOS and Windows.

The manifest lives in secrets/backup.yaml under the `portable` key. NixOS
backs up its whole home (selection in the same file), so every item with a
Linux path is present in NixOS snapshots under `linuxHome`. Windows snapshots
(host `hosts.windows`) carry a `profile:<snapshot path>` tag and an index at
`<profile>/.sh1m3ji/portable-index.json` naming the snapshot path of each item
they contain. For every item, the newest snapshot of either OS that contains
it wins.

Standard library only: the same file runs from Nix and from Windows' Python.
"""

import argparse
import datetime
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath

KEY_RELATIVE = ("Machine Backup Files", "sh1m3ji-age-pq-recovery.txt")
WRAPPED_SUFFIX = ".age"
AGE_HEADER = b"age-encryption.org/v1"
INDEX_RELATIVE = ".sh1m3ji/portable-index.json"
PROFILE_TAG = "profile:"
WINDOWS_BASES = ("Profile", "Documents", "Downloads", "Pictures", "Videos", "GnuPG")
ITEM_KEYS = {"id", "linux", "windows", "sops", "exclude", "secret"}
ID_PATTERN = re.compile(r"[a-z0-9][a-z0-9-]*")
SOPS_EXPRESSION = re.compile(r'(\["[^"\]]+"\])+')
RESERVED_WINDOWS_NAMES = {"CON", "PRN", "AUX", "NUL"} | {
    f"{prefix}{digit}" for prefix in ("COM", "LPT") for digit in "123456789¹²³"
}
INVALID_WINDOWS_CHARACTERS = set('<>:"|?*\\') | {chr(code) for code in range(32)}


class PortableError(Exception):
    pass


def log(message):
    print(f"portable: {message}", file=sys.stderr)


# Manifest ------------------------------------------------------------------


def relative_path(value, where):
    if not isinstance(value, str) or not value:
        raise PortableError(f"{where} must be a non-empty relative path")
    path = PurePosixPath(value)
    if path.is_absolute() or "\\" in value or any(part in ("", ".", "..") for part in value.split("/")):
        raise PortableError(f"{where} must be a relative path with '/' separators: {value!r}")
    return value


def validate_manifest(data):
    if not isinstance(data, dict) or data.get("version") != 1:
        raise PortableError("manifest version must be 1")
    home = data.get("linuxHome")
    if not isinstance(home, str) or not home.startswith("/") or home.endswith("/"):
        raise PortableError("linuxHome must be an absolute path without a trailing slash")
    hosts = data.get("hosts")
    if (
        not isinstance(hosts, dict)
        or not all(isinstance(hosts.get(name), str) and hosts[name] for name in ("linux", "windows"))
        or hosts["linux"] == hosts["windows"]
    ):
        raise PortableError("hosts.linux and hosts.windows must be distinct host names")
    items = data.get("items")
    if not isinstance(items, list) or not items:
        raise PortableError("items must be a non-empty list")
    seen = set()
    for item in items:
        if not isinstance(item, dict):
            raise PortableError("every item must be a mapping")
        identifier = item.get("id")
        if not isinstance(identifier, str) or not ID_PATTERN.fullmatch(identifier):
            raise PortableError(f"invalid item id: {identifier!r}")
        if identifier in seen:
            raise PortableError(f"duplicate item id: {identifier}")
        seen.add(identifier)
        unknown = set(item) - ITEM_KEYS
        if unknown:
            raise PortableError(f"{identifier}: unknown keys {sorted(unknown)}")
        if "linux" in item:
            relative_path(item["linux"], f"{identifier}.linux")
        if "sops" in item:
            if "linux" in item:
                raise PortableError(f"{identifier}: an item comes from either a Linux path or SOPS")
            if not isinstance(item["sops"], str) or not SOPS_EXPRESSION.fullmatch(item["sops"]):
                raise PortableError(f"{identifier}.sops must look like [\"a\"][\"b\"]")
        if "linux" not in item and "sops" not in item:
            raise PortableError(f"{identifier}: needs a linux path or a sops expression")
        windows = item.get("windows")
        if windows is not None:
            if not isinstance(windows, dict) or set(windows) - {"base", "path"}:
                raise PortableError(f"{identifier}.windows must have base and optional path")
            if windows.get("base") not in WINDOWS_BASES:
                raise PortableError(f"{identifier}.windows.base must be one of {', '.join(WINDOWS_BASES)}")
            if "path" in windows:
                relative_path(windows["path"], f"{identifier}.windows.path")
        elif "sops" in item:
            raise PortableError(f"{identifier}: a SOPS item needs a Windows target")
        excludes = item.get("exclude", [])
        if not isinstance(excludes, list) or not all(
            isinstance(pattern, str) and pattern.startswith("/") and "\n" not in pattern for pattern in excludes
        ):
            raise PortableError(f"{identifier}.exclude must list patterns anchored with '/'")
        if not isinstance(item.get("secret", False), bool):
            raise PortableError(f"{identifier}.secret must be true or false")
    return data


def load_manifest(path):
    try:
        data = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise PortableError(f"cannot read manifest {path}: {error}") from None
    return validate_manifest(data)


# Recovery key --------------------------------------------------------------


def default_search_roots():
    if os.name == "nt":
        drives = getattr(os, "listdrives", None)
        roots = drives() if drives else [f"{letter}:\\" for letter in "ABCDEFGHIJKLMNOPQRSTUVWXYZ"]
        return [Path(root) for root in roots if os.path.isdir(root)]
    roots = []
    try:
        with open("/proc/self/mounts", encoding="utf-8") as mounts:
            for line in mounts:
                mountpoint = re.sub(r"\\([0-7]{3})", lambda match: chr(int(match[1], 8)), line.split()[1])
                if mountpoint.startswith(("/run/media/", "/media/")):
                    roots.append(Path(mountpoint))
    except OSError:
        pass
    return roots


def key_candidates(roots):
    found = []
    for root in roots:
        plain = Path(root).joinpath(*KEY_RELATIVE)
        wrapped = plain.with_name(plain.name + WRAPPED_SUFFIX)
        for candidate in (wrapped, plain):
            if candidate.is_file():
                found.append(candidate)
                break
    return found


def sops_recipients(secrets_file):
    text = Path(secrets_file).read_text(encoding="utf-8")
    recipients = set(re.findall(r"recipient:\s*(age1[0-9a-z]+)", text))
    if not recipients:
        raise PortableError(f"no age recipients found in {secrets_file}")
    return recipients


def write_private(path, data):
    path = Path(path)
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "wb") as stream:
        stream.write(data)


def find_key(args):
    roots = [Path(root) for root in args.search_root] or default_search_roots()
    if args.key_file:
        candidates = [Path(args.key_file)]
    else:
        candidates = key_candidates(roots)
    if not candidates:
        searched = ", ".join(str(root) for root in roots) or "no mounted removable volumes"
        raise PortableError(f"no {'/'.join(KEY_RELATIVE)}[{WRAPPED_SUFFIX}] found (searched: {searched})")
    if len(candidates) > 1:
        raise PortableError("several recovery keys found; pass --key-file: " + ", ".join(map(str, candidates)))
    source = candidates[0]
    output = Path(args.output)
    with source.open("rb") as stream:
        header = stream.read(len(AGE_HEADER))
    if header == AGE_HEADER or header.startswith(b"-----BEGIN AGE"):
        log(f"unlocking {source}")
        if output.exists():
            output.unlink()
        subprocess.run([args.age, "--decrypt", "--output", str(output), str(source)], check=True)
        os.chmod(output, 0o600)
    else:
        log(f"warning: {source} is not passphrase-protected; wrap it with `age -p`")
        write_private(output, source.read_bytes())
    public = subprocess.run(
        [args.age_keygen, "-y", str(output)], check=True, capture_output=True, text=True
    ).stdout.split()
    if not set(public) & sops_recipients(args.secrets_file):
        output.unlink()
        raise PortableError(f"{source} is not a recipient of {args.secrets_file}")
    print(output)


# Restic --------------------------------------------------------------------


def parse_time(value):
    # restic writes nanoseconds; datetime accepts at most microseconds.
    value = re.sub(r"(\.\d{6})\d+", r"\1", value).replace("Z", "+00:00")
    return datetime.datetime.fromisoformat(value)


class Restic:
    def __init__(self, program, options, no_lock=False):
        self.base = [program] + [argument for option in options for argument in ("--option", option)]
        if no_lock:
            self.base.append("--no-lock")

    def run(self, *args, capture=True, stdout=None):
        command = self.base + list(args)
        result = subprocess.run(command, check=False, text=stdout is None, capture_output=capture, stdout=stdout)
        if result.returncode != 0:
            detail = (result.stderr or "").strip() if capture else ""
            raise PortableError(f"{' '.join(args[:1])} failed ({result.returncode}) {detail}".strip())
        return result.stdout

    def json_lines(self, *args):
        return [json.loads(line) for line in self.run(*args).splitlines() if line.startswith("{")]

    def snapshots(self, host):
        snapshots = json.loads(self.run("snapshots", "--json", "--host", host) or "[]")
        for snapshot in snapshots:
            snapshot["_time"] = parse_time(snapshot["time"])
        return sorted(snapshots, key=lambda snapshot: snapshot["_time"], reverse=True)

    def nodes(self, snapshot, paths):
        """Return {path: node} for those of `paths` present in the snapshot (one listing)."""
        wanted = set(paths)
        return {
            entry["path"]: entry
            for entry in self.json_lines("ls", "--json", snapshot, *sorted(wanted))
            if entry.get("struct_type") == "node" and entry.get("path") in wanted
        }

    def tree(self, snapshot, path):
        return [
            entry
            for entry in self.json_lines("ls", "--json", "--recursive", snapshot, path)
            if entry.get("struct_type") == "node" and entry.get("path") != path
        ]

    def dump(self, snapshot, path, destination):
        with open(destination, "wb") as stream:
            self.run("dump", snapshot, path, capture=False, stdout=stream)


# Windows-safe names --------------------------------------------------------


def simple_upper(name):
    # NTFS compares names with a per-character upcase table, not full case folding.
    return "".join(character.upper() if len(character.upper()) == 1 else character for character in name)


def windows_name_problem(name):
    if not name:
        return "empty name"
    if "�" in name:
        return "name is not valid UTF-8"
    if INVALID_WINDOWS_CHARACTERS & set(name):
        return "character not allowed on Windows"
    if name[-1] in ". ":
        return "trailing dot or space"
    if simple_upper(name.split(".")[0].rstrip(" ")) in RESERVED_WINDOWS_NAMES:
        return "reserved device name"
    return None


def exclude_pattern(relative_parts, separator):
    # Restic trims line ends, expands $VARS, and Windows has no glob escaping,
    # so each awkward character becomes a single-character wildcard.
    escaped = []
    for part in relative_parts:
        part = "".join("?" if character in "*?[]\\$" or ord(character) < 32 else character for character in part)
        if part.endswith(" "):
            part = part[:-1] + "?"
        escaped.append(part)
    return separator + separator.join(escaped)


def windows_exclusions(root, nodes, separator="\\"):
    """Return (patterns, reasons) excluding entries that cannot exist on NTFS."""
    root_parts = PurePosixPath(root).parts
    by_directory = {}
    rejected = {}
    for node in nodes:
        parts = PurePosixPath(node["path"]).parts[len(root_parts):]
        if not parts:
            continue
        problem = "symbolic link" if node.get("type") == "symlink" else windows_name_problem(parts[-1])
        if problem:
            rejected[parts] = problem
        by_directory.setdefault(parts[:-1], {}).setdefault(simple_upper(parts[-1]), []).append(parts)
    for siblings in by_directory.values():
        for group in siblings.values():
            if len(group) > 1:
                for parts in group:
                    rejected.setdefault(parts, "differs from a sibling only by letter case")
    # Excluding a directory already excludes everything beneath it.
    kept = [
        parts
        for parts in sorted(rejected)
        if not any(parts[:length] in rejected for length in range(1, len(parts)))
    ]
    reasons = {"/".join(parts): rejected[parts] for parts in kept}
    return [exclude_pattern(parts, separator) for parts in kept], reasons


# Targets -------------------------------------------------------------------


def known_folder(name):
    import ctypes
    import uuid
    from ctypes import wintypes

    folder_ids = {
        "Documents": "FDD39AD0-238F-46AF-ADB4-6C85480369C7",
        "Downloads": "374DE290-123F-4565-9164-39C4925E467B",
        "Pictures": "33E28130-4E1E-4676-835A-98395C3BC3BB",
        "Videos": "18989B1D-99B5-455B-841C-AB7C74E4DDFC",
    }
    guid = (ctypes.c_byte * 16).from_buffer_copy(uuid.UUID(folder_ids[name]).bytes_le)
    pointer = ctypes.c_wchar_p()
    shell32 = ctypes.windll.shell32
    shell32.SHGetKnownFolderPath.argtypes = [ctypes.c_void_p, wintypes.DWORD, wintypes.HANDLE, ctypes.POINTER(ctypes.c_wchar_p)]
    if shell32.SHGetKnownFolderPath(ctypes.byref(guid), 0x8000, None, ctypes.byref(pointer)) != 0:
        raise PortableError(f"Windows could not resolve the {name} folder")
    try:
        return Path(pointer.value)
    finally:
        ctypes.windll.ole32.CoTaskMemFree(pointer)


def gnupg_home():
    gpgconf = shutil.which("gpgconf")
    if gpgconf:
        result = subprocess.run([gpgconf, "--list-dirs", "homedir"], capture_output=True, text=True, check=False)
        if result.returncode == 0 and result.stdout.strip():
            return Path(result.stdout.strip().replace("%3a", ":"))
    return Path(os.environ["APPDATA"]) / "gnupg"


def windows_target(item, test_root=None):
    windows = item["windows"]
    base = windows["base"]
    if test_root:
        directory = Path(test_root) / base
    elif base == "Profile":
        directory = Path(os.environ["USERPROFILE"])
    elif base == "GnuPG":
        directory = gnupg_home()
    else:
        directory = known_folder(base)
    return directory.joinpath(*windows.get("path", "").split("/")) if windows.get("path") else directory


def item_target(item, target_os, home, test_root):
    if target_os == "linux":
        return Path(home).joinpath(*item["linux"].split("/")) if "linux" in item else None
    return windows_target(item, test_root) if "windows" in item else None


# Restore -------------------------------------------------------------------


def windows_index(restic, snapshot):
    profiles = [tag[len(PROFILE_TAG):] for tag in snapshot.get("tags") or [] if tag.startswith(PROFILE_TAG)]
    if len(profiles) != 1:
        log(f"skipping Windows snapshot {snapshot['short_id']}: expected one {PROFILE_TAG} tag")
        return {}
    with tempfile.TemporaryDirectory(prefix="sh1m3ji-portable-") as directory:
        destination = Path(directory) / "index.json"
        try:
            restic.dump(snapshot["id"], f"{profiles[0]}/{INDEX_RELATIVE}", destination)
            index = json.loads(destination.read_text(encoding="utf-8"))
        except (PortableError, ValueError) as error:
            log(f"skipping Windows snapshot {snapshot['short_id']}: unreadable index ({error})")
            return {}
    if index.get("version") != 1 or not isinstance(index.get("items"), dict):
        log(f"skipping Windows snapshot {snapshot['short_id']}: unsupported index")
        return {}
    return index["items"]


def choose_sources(restic, manifest, items):
    """Find, per item, the newest snapshot of either OS that contains it."""
    wanted = {item["id"]: f"{manifest['linuxHome']}/{item['linux']}" for item in items if "linux" in item}
    chosen = {}
    pending = dict(wanted)
    for snapshot in restic.snapshots(manifest["hosts"]["linux"]):
        if not pending:
            break
        found = restic.nodes(snapshot["id"], pending.values())
        for identifier, path in list(pending.items()):
            if path in found:
                chosen[identifier] = (snapshot, path, found[path])
                del pending[identifier]
    settled = set()
    for snapshot in restic.snapshots(manifest["hosts"]["windows"]):
        # Newest first: a Windows source only replaces an older choice.
        open_items = {
            identifier
            for identifier in wanted
            if identifier not in settled
            and (identifier not in chosen or chosen[identifier][0]["_time"] < snapshot["_time"])
        }
        if not open_items:
            break
        index = windows_index(restic, snapshot)
        paths = {identifier: index[identifier] for identifier in open_items if isinstance(index.get(identifier), str)}
        found = restic.nodes(snapshot["id"], paths.values()) if paths else {}
        for identifier, path in paths.items():
            if path in found:
                chosen[identifier] = (snapshot, path, found[path])
                settled.add(identifier)
    return chosen


def normalize_linux_modes(target, secret, owner):
    paths = [target] if target.is_file() else [target] + sorted(target.rglob("*"))
    for path in paths:
        if path.is_symlink():
            continue
        if path.is_dir():
            os.chmod(path, 0o700 if secret else 0o755)
        else:
            os.chmod(path, 0o600 if secret else 0o644)
        if owner:
            os.chown(path, *owner, follow_symlinks=False)


def protect_windows(target):
    user = os.environ.get("USERNAME")
    if not user:
        raise PortableError("USERNAME is not set")
    grant = "(OI)(CI)F" if target.is_dir() else "F"
    subprocess.run(
        ["icacls", str(target), "/inheritance:r", "/grant:r", f"{user}:{grant}", f"SYSTEM:{grant}", "/Q"],
        check=True,
        stdout=subprocess.DEVNULL,
    )


def restore_tree(restic, snapshot, path, target, excludes, target_os):
    target.mkdir(parents=True, exist_ok=True)
    patterns = list(excludes)
    if target_os == "windows":
        separator = os.sep
        patterns = [pattern.replace("/", separator) for pattern in patterns]
        extra, reasons = windows_exclusions(path, restic.tree(snapshot["id"], path), separator)
        for relative, reason in reasons.items():
            log(f"  not restoring {relative}: {reason}")
        patterns += extra
    with tempfile.TemporaryDirectory(prefix="sh1m3ji-portable-") as directory:
        exclude_file = Path(directory) / "excludes"
        exclude_file.write_text("".join(f"{pattern}\n" for pattern in patterns), encoding="utf-8")
        restic.run(
            "restore", f"{snapshot['id']}:{path}", "--target", str(target),
            "--overwrite", "always", "--delete", "--exclude-file", str(exclude_file),
        )


def restore_file(restic, snapshot, path, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    os.close(descriptor)
    try:
        restic.dump(snapshot["id"], path, temporary)
        os.replace(temporary, target)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def restore_sops_item(args, item, target):
    if not (args.secrets_file and args.age_key):
        log(f"{item['id']}: skipped, needs --secrets-file and --age-key")
        return False
    environment = dict(os.environ, SOPS_AGE_KEY_FILE=str(args.age_key))
    value = subprocess.run(
        [args.sops, "decrypt", "--extract", item["sops"], str(args.secrets_file)],
        check=True, capture_output=True, env=environment,
    ).stdout
    target.parent.mkdir(parents=True, exist_ok=True)
    write_private(target, value)
    return True


def restore(args):
    manifest = load_manifest(args.manifest)
    restic = Restic(args.restic, args.restic_option, args.no_lock)
    items = [item for item in manifest["items"] if item_target(item, args.os, args.home, args.windows_root)]
    base_time = None
    if args.base_snapshot:
        base = json.loads(restic.run("snapshots", "--json", args.base_snapshot))
        if len(base) != 1:
            raise PortableError(f"base snapshot {args.base_snapshot} not found")
        base_time = parse_time(base[0]["time"])
    chosen = choose_sources(restic, manifest, items)
    owner = None
    if args.os == "linux" and hasattr(os, "geteuid") and os.geteuid() == 0:
        home_stat = Path(args.home).stat()
        owner = (home_stat.st_uid, home_stat.st_gid)
    failures = 0
    for item in items:
        target = item_target(item, args.os, args.home, args.windows_root)
        secret = item.get("secret", False)
        if "sops" in item:
            print(f"{item['id']:<24} sops        -> {target}")
            if not args.dry_run and restore_sops_item(args, item, target) and not args.windows_root:
                protect_windows(target)
            continue
        source = chosen.get(item["id"])
        if not source:
            print(f"{item['id']:<24} missing     (no snapshot contains it)")
            continue
        snapshot, path, node = source
        origin = "windows" if snapshot["hostname"] == manifest["hosts"]["windows"] else "linux"
        if base_time is not None and (origin == "linux" or snapshot["_time"] <= base_time):
            print(f"{item['id']:<24} base        (already restored)")
            continue
        print(f"{item['id']:<24} {origin:<7} {snapshot['short_id']} {snapshot['time'][:19]} -> {target}")
        if args.dry_run:
            continue
        try:
            if node["type"] == "dir":
                restore_tree(restic, snapshot, path, target, item.get("exclude", []), args.os)
            elif node["type"] == "file":
                restore_file(restic, snapshot, path, target)
            else:
                log(f"{item['id']}: skipped, snapshot entry is a {node['type']}")
                continue
            if args.os == "linux" and origin == "windows":
                normalize_linux_modes(target, secret, owner)
            elif args.os == "linux" and owner:
                os.chown(target, *owner)
            if args.os == "windows" and secret and not args.windows_root:
                protect_windows(target)
        except (PortableError, OSError, subprocess.CalledProcessError) as error:
            failures += 1
            log(f"{item['id']}: restore failed: {error}")
    if failures:
        raise PortableError(f"{failures} item(s) failed to restore")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)

    validate = commands.add_parser("validate", help="check a manifest")
    validate.add_argument("--manifest", required=True)

    key = commands.add_parser("find-key", help="find and unlock the recovery age key on removable media")
    key.add_argument("--secrets-file", required=True, help="SOPS file whose recipients the key must match")
    key.add_argument("--output", required=True, help="where to write the unlocked key (use a tmpfs)")
    key.add_argument("--search-root", action="append", default=[])
    key.add_argument("--key-file", help="use this key instead of searching")
    key.add_argument("--age", default="age")
    key.add_argument("--age-keygen", default="age-keygen")

    restore_parser = commands.add_parser("restore", help="restore portable items from the newest snapshots")
    restore_parser.add_argument("--os", required=True, choices=("linux", "windows"))
    restore_parser.add_argument("--manifest", required=True)
    restore_parser.add_argument("--home", help="Linux home to restore into (e.g. /mnt/home/rin)")
    restore_parser.add_argument("--base-snapshot", help="Linux snapshot already restored; only newer items are applied")
    restore_parser.add_argument("--secrets-file", type=Path, help="SOPS file for items sourced from SOPS")
    restore_parser.add_argument("--age-key", type=Path, help="unlocked age key for --secrets-file")
    restore_parser.add_argument("--windows-root", help=argparse.SUPPRESS)
    restore_parser.add_argument("--restic", default="restic")
    restore_parser.add_argument("--restic-option", action="append", default=[])
    restore_parser.add_argument("--sops", default="sops")
    restore_parser.add_argument("--dry-run", action="store_true")
    restore_parser.add_argument("--no-lock", action="store_true", help="read the repository without lock files")

    args = parser.parse_args(argv)
    try:
        if args.command == "validate":
            manifest = load_manifest(args.manifest)
            print(f"manifest ok: {len(manifest['items'])} items")
        elif args.command == "find-key":
            find_key(args)
        else:
            if args.os == "linux" and not args.home:
                parser.error("--home is required with --os linux")
            restore(args)
    except PortableError as error:
        log(f"error: {error}")
        return 1
    except subprocess.CalledProcessError as error:
        log(f"error: {error.cmd[0]} exited with {error.returncode}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
