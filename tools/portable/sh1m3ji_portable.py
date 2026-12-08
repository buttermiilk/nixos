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
import contextlib
import datetime
import json
import os
import re
import secrets
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path, PurePosixPath

KEY_RELATIVE = ("Machine Backup Files", "sh1m3ji-age-pq-recovery.txt")
WRAPPED_SUFFIX = ".age"
AGE_HEADER = b"age-encryption.org/v1"
INDEX_RELATIVE = ".sh1m3ji/portable-index.json"
RESTORED_MARKER = ".sh1m3ji/restored"
PROFILE_TAG = "profile:"
WINDOWS_BASES = ("Profile", "AppData", "Documents", "Downloads", "Pictures", "Videos", "GnuPG")
ITEM_KEYS = {"id", "linux", "windows", "sops", "exclude", "secret"}
ID_PATTERN = re.compile(r"[a-z0-9][a-z0-9-]*")
SOPS_EXPRESSION = re.compile(r'(\["[^"\]]+"\])+')
RESERVED_WINDOWS_NAMES = {"CON", "PRN", "AUX", "NUL"} | {
    f"{prefix}{digit}" for prefix in ("COM", "LPT") for digit in "123456789¹²³"
}
INVALID_WINDOWS_CHARACTERS = set('<>:"|?*\\') | {chr(code) for code in range(32)}
WINDOWS_METADATA = ("desktop.ini", "Thumbs.db")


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
    if not getattr(args, "quiet", False):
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
        # Bytes, decoded here as UTF-8 (restic's output). Text mode would use the locale's code page,
        # and on Windows a name it cannot decode kills the reader thread: stdout comes back as None.
        result = subprocess.run(command, check=False, capture_output=capture, stdout=stdout)
        if result.returncode != 0:
            detail = (result.stderr or b"").decode("utf-8", "replace").strip() if capture else ""
            raise PortableError(f"{' '.join(args[:1])} failed ({result.returncode}) {detail}".strip())
        if not capture:
            return None
        try:
            return result.stdout.decode("utf-8")
        except UnicodeDecodeError as error:
            raise PortableError(f"{' '.join(args[:1])} printed output that is not UTF-8: {error}") from None

    def json_lines(self, *args):
        return [json.loads(line) for line in self.run(*args).splitlines() if line.startswith("{")]

    def snapshots(self, *hosts):
        arguments = [argument for host in hosts for argument in ("--host", host)]
        snapshots = json.loads(self.run("snapshots", "--json", *arguments) or "[]")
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

    def trees(self, snapshot, paths):
        """Return {path: [nodes below it]} for directories in one snapshot (one listing)."""
        roots = sorted(set(paths), key=len, reverse=True)
        found = {path: [] for path in roots}
        for entry in self.json_lines("ls", "--json", "--recursive", snapshot, *roots):
            if entry.get("struct_type") != "node":
                continue
            for root in roots:
                if entry.get("path", "").startswith(root + "/"):
                    found[root].append(entry)
                    break
        return found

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
        result = subprocess.run([gpgconf, "--list-dirs", "homedir"], capture_output=True, text=True,
                                encoding="utf-8", errors="replace", check=False)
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
    elif base == "AppData":
        directory = Path(os.environ["APPDATA"])
    elif base == "GnuPG":
        directory = gnupg_home()
    else:
        directory = known_folder(base)
    return directory.joinpath(*windows.get("path", "").split("/")) if windows.get("path") else directory


def profile_directory(test_root=None):
    return Path(test_root) / "Profile" if test_root else Path(os.environ["USERPROFILE"])


def snapshot_path(path):
    """The path restic records for a backup source (C:\\Users\\Rin becomes /C/Users/Rin)."""
    resolved = Path(path).resolve()
    if os.name == "nt":
        drive, rest = resolved.drive, resolved.as_posix()[len(resolved.drive):]
        return f"/{drive.rstrip(':')}{rest}"
    return resolved.as_posix()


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
    hosts = manifest["hosts"]
    snapshots = restic.snapshots(hosts["linux"], hosts["windows"])
    for snapshot in (snapshot for snapshot in snapshots if snapshot["hostname"] == hosts["linux"]):
        if not pending:
            break
        found = restic.nodes(snapshot["id"], pending.values())
        for identifier, path in list(pending.items()):
            if path in found:
                chosen[identifier] = (snapshot, path, found[path])
                del pending[identifier]
    settled = set()
    for snapshot in (snapshot for snapshot in snapshots if snapshot["hostname"] == hosts["windows"]):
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


def local_nodes(root):
    """The local tree in restic's `ls` shape, for windows_exclusions."""
    nodes = []
    for directory, names, files in os.walk(root):
        for name in names + files:
            path = Path(directory) / name
            kind = "symlink" if path.is_symlink() else "dir" if path.is_dir() else "file"
            nodes.append({"path": path.as_posix(), "type": kind})
    return nodes


@contextlib.contextmanager
def shared_rclone_server(repository, rclone_program="rclone", append_only=True):
    """Run one authenticated local `rclone serve restic` daemon for an `rclone:` repository.

    Reusing a single rclone server across all restic invocations keeps Google Drive's
    listed-object cache (`--cache-objects`, enabled by default) hot in memory instead of
    cold-listing Drive on every restic call, and avoids Windows stdio pipe overhead.
    """
    if not repository or not repository.startswith("rclone:"):
        yield repository, []
        return
    remote = repository[len("rclone:"):]
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
        probe.bind(("127.0.0.1", 0))
        port = probe.getsockname()[1]
    user = secrets.token_hex(8)
    password = secrets.token_hex(16)
    command = [
        rclone_program, "serve", "restic", remote,
        "--addr", f"127.0.0.1:{port}",
        "--user", user, "--pass", password,
        "--fast-list",
        "--drive-chunk-size", "64M", "--buffer-size", "32M",
        "--tpslimit", "20", "--tpslimit-burst", "32",
        "--drive-pacer-min-sleep", "10ms",
    ]
    if append_only:
        command.append("--append-only")
    process = subprocess.Popen(command, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
    try:
        deadline = time.monotonic() + 20.0
        ready = False
        while time.monotonic() < deadline:
            if process.poll() is not None:
                detail = (process.stderr.read() or b"").decode("utf-8", "replace").strip()
                raise PortableError(f"rclone serve restic exited early ({process.returncode}): {detail}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.5):
                    ready = True
                    break
            except OSError:
                time.sleep(0.2)
        if not ready:
            raise PortableError("rclone serve restic did not start listening in time")
        yield f"rest:http://{user}:{password}@127.0.0.1:{port}/", ["rest.connections=16"]
    finally:
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)


def restore_tree(restic, snapshot, path, target, excludes, target_os, origin, tree=None):
    target.mkdir(parents=True, exist_ok=True)
    patterns = list(excludes) + list(WINDOWS_METADATA)
    if target_os == "windows":
        separator = os.sep
        patterns = [pattern.replace("/", separator) for pattern in patterns]
        if tree is None:
            tree = restic.trees(snapshot["id"], [path])[path]
        extra, reasons = windows_exclusions(path, tree, separator)
        for relative, reason in reasons.items():
            log(f"  not restoring {relative}: {reason}")
        patterns += extra
    elif origin == "windows":
        # Windows could not hold these, so their absence there is not a deletion: keep them.
        extra, reasons = windows_exclusions(target.as_posix(), local_nodes(target), "/")
        for relative, reason in reasons.items():
            log(f"  keeping local {relative} ({reason})")
        patterns += extra
    with tempfile.TemporaryDirectory(prefix="sh1m3ji-portable-") as directory:
        exclude_file = Path(directory) / "excludes"
        exclude_file.write_text("".join(f"{pattern}\n" for pattern in patterns), encoding="utf-8")
        restic.run(
            "restore", f"{snapshot['id']}:{path}", "--target", str(target),
            "--overwrite", "always", "--delete", "--exclude-file", str(exclude_file),
            "--verbose=1", capture=False,
        )


def staged_path(staging, snapshot_path):
    """Where `restic restore --target staging` puts a snapshot path (/C/Users/... or /home/...)."""
    return staging.joinpath(*PurePosixPath(snapshot_path).parts[1:])


def restore_files(restic, snapshot, jobs, staging_parent):
    """Restore single-file items from one snapshot in one run, then move each into place.

    `jobs` is [(snapshot path, target)]; returns {target: error or None}. The staging
    directory sits beside the targets so the final move is a same-volume rename."""
    staging_parent.mkdir(parents=True, exist_ok=True)
    results = {}
    with tempfile.TemporaryDirectory(prefix=".sh1m3ji-staging-", dir=staging_parent) as directory:
        staging = Path(directory)
        includes = staging / ".includes"
        includes.write_text("".join(f"{path}\n" for path, _ in jobs), encoding="utf-8")
        try:
            restic.run(
                "restore", snapshot["id"], "--target", str(staging / "tree"),
                "--include-file", str(includes), "--verbose=1", capture=False,
            )
        except PortableError as error:
            return {target: error for _, target in jobs}
        for path, target in jobs:
            source = staged_path(staging / "tree", path)
            try:
                if not source.is_file():
                    raise PortableError(f"{path} was not restored")
                target.parent.mkdir(parents=True, exist_ok=True)
                try:
                    os.replace(source, target)
                except OSError:
                    shutil.move(str(source), str(target))  # another volume
                if os.name == "nt":
                    # A moved file keeps the staging directory's ACL (Python creates it for the
                    # owner and Administrators only); inherit the destination's like a new file.
                    subprocess.run(["icacls", str(target), "/reset", "/Q"], check=True, stdout=subprocess.DEVNULL)
                results[target] = None
            except (PortableError, OSError) as error:
                results[target] = error
    return results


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
    rclone_program = "rclone"
    restic_options = []
    for option in args.restic_option:
        if option.startswith("rclone.program="):
            rclone_program = option.split("=", 1)[1]
        else:
            restic_options.append(option)
    original_repo = os.environ.get("RESTIC_REPOSITORY", "")
    with shared_rclone_server(original_repo, rclone_program=rclone_program, append_only=True) as (repo_url, extra_opts):
        if repo_url != original_repo:
            os.environ["RESTIC_REPOSITORY"] = repo_url
            restic_options = [opt for opt in restic_options if not opt.startswith("rclone.")] + extra_opts
        try:
            _restore_with_repo(args, manifest, restic_options)
        finally:
            if repo_url != original_repo:
                os.environ["RESTIC_REPOSITORY"] = original_repo


def _restore_with_repo(args, manifest, restic_options):
    # Read-only and run while this machine is the only one using the repository, so no
    # lock files: on Google Drive each lock costs two more round trips per restic run.
    restic = Restic(args.restic, restic_options, no_lock=True)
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

    # Plan every item first, then restore with as few restic runs as possible.
    jobs = []
    for item in items:
        target = item_target(item, args.os, args.home, args.windows_root)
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
        if node["type"] not in ("dir", "file"):
            log(f"{item['id']}: skipped, snapshot entry is a {node['type']}")
            continue
        jobs.append({"item": item, "target": target, "snapshot": snapshot, "path": path,
                     "type": node["type"], "origin": origin})
    if args.dry_run:
        return

    errors = {}
    by_snapshot = {}
    for job in jobs:
        by_snapshot.setdefault(job["snapshot"]["id"], []).append(job)
    for snapshot_id, group in by_snapshot.items():
        directories = [job for job in group if job["type"] == "dir"]
        trees = {}
        if args.os == "windows" and directories:
            try:
                trees = restic.trees(snapshot_id, [job["path"] for job in directories])
            except PortableError as error:
                errors.update({job["item"]["id"]: error for job in directories})
                directories = []
        for job in directories:
            try:
                restore_tree(restic, job["snapshot"], job["path"], job["target"], job["item"].get("exclude", []),
                             args.os, job["origin"], trees.get(job["path"]))
            except (PortableError, OSError, subprocess.CalledProcessError) as error:
                errors[job["item"]["id"]] = error
        files = [job for job in group if job["type"] == "file"]
        if files:
            staging_parent = profile_directory(args.windows_root) if args.os == "windows" else Path(args.home)
            results = restore_files(restic, files[0]["snapshot"], [(job["path"], job["target"]) for job in files],
                                    staging_parent)
            errors.update({job["item"]["id"]: results[job["target"]] for job in files if results[job["target"]]})

    for job in jobs:
        identifier, target = job["item"]["id"], job["target"]
        if identifier in errors:
            log(f"{identifier}: restore failed: {errors[identifier]}")
            continue
        try:
            # Gecko/Zen profiles carry OS-specific paths in compatibility.ini and pkcs11.txt;
            # removing them on cross-OS restore lets the browser regenerate them cleanly.
            if job["type"] == "dir" and job["origin"] != args.os and (target / "prefs.js").is_file():
                for stale in ("compatibility.ini", "pkcs11.txt", "lock", ".parentlock", "parent.lock"):
                    stale_path = target / stale
                    if stale_path.is_file() or stale_path.is_symlink():
                        stale_path.unlink()
            if args.os == "linux" and job["origin"] == "windows":
                normalize_linux_modes(target, job["item"].get("secret", False), owner)
            elif args.os == "linux" and owner:
                os.chown(target, *owner)
            if args.os == "windows" and job["item"].get("secret", False) and not args.windows_root:
                protect_windows(target)
        except (OSError, subprocess.CalledProcessError) as error:
            errors[identifier] = error
            log(f"{identifier}: restore failed: {error}")
    if errors:
        raise PortableError(f"{len(errors)} item(s) failed to restore")
    if args.os == "windows":
        # The Windows backup refuses to run before this, so an empty fresh
        # install never becomes the newest copy of an item.
        marker = profile_directory(args.windows_root) / RESTORED_MARKER
        marker.parent.mkdir(parents=True, exist_ok=True)
        marker.write_text(datetime.datetime.now(datetime.timezone.utc).isoformat() + "\n", encoding="utf-8")


def restrict_to_administrators(path):
    """Admin-only directory: readable by elevated Rin and SYSTEM, not by a normal session."""
    path.mkdir(parents=True, exist_ok=True)
    if os.name == "nt":
        # Well-known SIDs avoid localized group names.
        subprocess.run(
            ["icacls", str(path), "/inheritance:r", "/grant:r", "*S-1-5-32-544:(OI)(CI)F",
             "*S-1-5-18:(OI)(CI)F", "/Q"],
            check=True, stdout=subprocess.DEVNULL,
        )
    else:
        os.chmod(path, 0o700)


def sops_value(sops, secrets_file, expression, key_file):
    environment = dict(os.environ, SOPS_AGE_KEY_FILE=str(key_file))
    return subprocess.run(
        [sops, "decrypt", "--extract", expression, str(secrets_file)],
        check=True, capture_output=True, env=environment,
    ).stdout


def windows_setup(args):
    """First sign-in: unlock the recovery key, store backup credentials, restore portable items."""
    tools = Path(args.tools)
    state = Path(args.state)
    settings = json.loads(Path(args.settings).read_text(encoding="utf-8"))
    binary = lambda name: str(tools / "bin" / (name + (".exe" if os.name == "nt" else "")))  # noqa: E731
    secrets_file = tools / "secrets" / "secrets.yaml"
    backup_file = tools / "secrets" / "backup.yaml"
    restrict_to_administrators(state)
    key = state / "recovery.key"
    try:
        find_key(argparse.Namespace(
            search_root=args.search_root, key_file=args.key_file, output=str(key),
            secrets_file=str(secrets_file), age=binary("age"), age_keygen=binary("age-keygen"), quiet=True,
        ))
        sops = binary("sops")
        manifest = json.loads(subprocess.run(
            [sops, "decrypt", "--extract", '["portable"]', "--output-type", "json", str(backup_file)],
            check=True, capture_output=True, env=dict(os.environ, SOPS_AGE_KEY_FILE=str(key)),
        ).stdout)
        validate_manifest(manifest)
        write_private(state / "portable.json", json.dumps(manifest, indent=2).encode())
        write_private(state / "restic-password", sops_value(sops, secrets_file, '["rin"]["restic-password"]', key))
        token = sops_value(sops, secrets_file, '["rin"]["google-drive-token"]', key).decode().strip()
        client_id = sops_value(sops, secrets_file, '["rin"]["google-drive-client-id"]', key).decode().strip()
        client_secret = sops_value(sops, secrets_file, '["rin"]["google-drive-client-secret"]', key).decode().strip()
        write_private(state / "rclone.conf", (
            f"[gdrive]\ntype = drive\nscope = drive\nclient_id = {client_id}\n"
            f"client_secret = {client_secret}\ntoken = {token}\n"
        ).encode())
        repository = args.repository or settings["repository"]
        write_private(state / "settings.json", json.dumps({"version": 1, "repository": repository}).encode())
        # restic runs rclone from PATH; this avoids quoting "C:\\Program Files" in rclone.program.
        os.environ["PATH"] = str(tools / "bin") + os.pathsep + os.environ.get("PATH", "")
        os.environ.update(
            RESTIC_REPOSITORY=repository,
            RESTIC_PASSWORD_FILE=str(state / "restic-password"),
            RCLONE_CONFIG=str(state / "rclone.conf"),
            RCLONE_TPSLIMIT="20", RCLONE_TPSLIMIT_BURST="32",
            RCLONE_DRIVE_CHUNK_SIZE="64M", RCLONE_BUFFER_SIZE="32M",
            RCLONE_FAST_LIST="true", RCLONE_DRIVE_PACER_MIN_SLEEP="10ms",
        )
        log("backup credentials stored in " + str(state))
        restic_options = [f"rclone.program={binary('rclone')}"] if repository.startswith("rclone:") else []
        restore(argparse.Namespace(
            os="windows", manifest=str(state / "portable.json"), home=None, base_snapshot=None,
            secrets_file=secrets_file, age_key=key, windows_root=args.windows_root,
            restic=binary("restic"), restic_option=restic_options,
            sops=sops, dry_run=args.dry_run, no_lock=args.dry_run,
        ))
    finally:
        if key.exists():
            key.unlink()


def profile_extras(profile, covered):
    """Visible top-level profile entries no portable item covers (Desktop, Music, new folders).

    They ride along in Windows snapshots as a safety net and are never restored automatically.
    Hidden/system entries (AppData, NTUSER), dot-entries (tool state, caches), junctions, and
    OneDrive (already synced) are left out."""
    covered = [Path(path) for path in covered]
    hidden = getattr(stat, "FILE_ATTRIBUTE_HIDDEN", 0) | getattr(stat, "FILE_ATTRIBUTE_SYSTEM", 0)
    reparse = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0)
    extras = []
    for entry in sorted(profile.iterdir(), key=lambda path: path.name.lower()):
        attributes = getattr(entry.lstat(), "st_file_attributes", 0)
        if (entry.name.startswith(".") or entry.name.lower().startswith("onedrive") or entry.is_symlink()
                or attributes & (hidden | reparse)):
            continue
        if any(target == entry or entry in target.parents for target in covered):
            continue
        extras.append(entry)
    return extras


def windows_backup(args):
    """Back up the portable items of this Windows profile, with the index restore needs."""
    manifest = load_manifest(args.manifest)
    profile = profile_directory(args.windows_root)
    marker = profile / RESTORED_MARKER
    if not marker.exists() and not args.force:
        raise PortableError(
            f"{marker} is missing: restore this install first (or pass --force for a deliberate first backup)"
        )
    sources, index, excludes = [], {}, []
    covered = [windows_target(item, args.windows_root) for item in manifest["items"] if "windows" in item]
    for item in manifest["items"]:
        if "windows" not in item or "sops" in item:
            continue
        target = windows_target(item, args.windows_root)
        if not target.exists():
            log(f"{item['id']}: not present, skipped")
            continue
        recorded = snapshot_path(target)
        sources.append(str(target))
        index[item["id"]] = recorded
        separator = os.sep
        for pattern in item.get("exclude", []):
            excludes.append(str(target) + pattern.replace("/", separator))
        print(f"{item['id']:<24} {target}")
    excludes += WINDOWS_METADATA
    if not sources:
        raise PortableError("none of the portable items exist in this profile")
    extras = profile_extras(profile, covered)
    if extras:
        print("extras (kept in the backup, never restored automatically):", ", ".join(path.name for path in extras))
    sources += [str(path) for path in extras]
    index_file = profile / INDEX_RELATIVE
    index_file.parent.mkdir(parents=True, exist_ok=True)
    index_file.write_text(json.dumps({"version": 1, "items": index, "extras": [snapshot_path(path) for path in extras]},
                                     indent=2) + "\n", encoding="utf-8")
    sources.append(str(index_file))
    tags = ["os:windows", "portable", f"{PROFILE_TAG}{snapshot_path(profile)}"]
    if args.dry_run:
        print("tags:", ", ".join(tags))
        return
    restic = Restic(args.restic, args.restic_option)
    with tempfile.TemporaryDirectory(prefix="sh1m3ji-portable-") as directory:
        files = Path(directory) / "files"
        files.write_text("".join(f"{source}\n" for source in sources), encoding="utf-8")
        exclude_file = Path(directory) / "excludes"
        exclude_file.write_text("".join(f"{pattern}\n" for pattern in excludes), encoding="utf-8")
        command = restic.base + [
            "backup", "--host", manifest["hosts"]["windows"], "--tag", ",".join(tags),
            "--files-from-verbatim", str(files), "--exclude-file", str(exclude_file), "--exclude-caches",
        ]
        if args.use_fs_snapshot:
            command.append("--use-fs-snapshot")
        result = subprocess.run(command, check=False)
    if result.returncode == 3:
        log("warning: some files could not be read; the snapshot is incomplete")
    elif result.returncode != 0:
        raise PortableError(f"restic backup failed ({result.returncode})")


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

    setup_parser = commands.add_parser("windows-setup", help="first sign-in: unlock key, store credentials, restore")
    setup_parser.add_argument("--tools", required=True, help="bin/ and secrets/ installed with the image")
    setup_parser.add_argument("--state", required=True, help="admin-only directory for the backup credentials")
    setup_parser.add_argument("--settings", required=True, help="backup-settings.json")
    setup_parser.add_argument("--repository", help="override the repository (testing)")
    setup_parser.add_argument("--search-root", action="append", default=[])
    setup_parser.add_argument("--key-file")
    setup_parser.add_argument("--dry-run", action="store_true")
    setup_parser.add_argument("--windows-root", help=argparse.SUPPRESS)

    backup_parser = commands.add_parser("windows-backup", help="back up this Windows profile's portable items")
    backup_parser.add_argument("--manifest", required=True)
    backup_parser.add_argument("--restic", default="restic")
    backup_parser.add_argument("--restic-option", action="append", default=[])
    backup_parser.add_argument("--use-fs-snapshot", action="store_true", help="read through a VSS snapshot (elevated)")
    backup_parser.add_argument("--force", action="store_true", help="back up even though this install never restored")
    backup_parser.add_argument("--dry-run", action="store_true")
    backup_parser.add_argument("--windows-root", help=argparse.SUPPRESS)

    args = parser.parse_args(argv)
    try:
        if args.command == "validate":
            manifest = load_manifest(args.manifest)
            print(f"manifest ok: {len(manifest['items'])} items")
        elif args.command == "find-key":
            find_key(args)
        elif args.command == "windows-setup":
            windows_setup(args)
        elif args.command == "windows-backup":
            windows_backup(args)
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
