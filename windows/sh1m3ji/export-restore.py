import argparse
from datetime import datetime
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from identity_export import export_identities


CONFIG = Path(__file__).resolve().parent
LINUX_HOME = "/home/rin"
KEY_ARCHIVE = Path("Documents/Backups/sh1m3ji-migration-keys.tar.age")
WINDOWS_RESERVED = re.compile(r"^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])$", re.I)


def windows_name(name):
    return (
        not name.endswith((".", " "))
        and not re.search(r'[<>:"/\\|?*\x00-\x1f\ud800-\udfff]', name)
        and not WINDOWS_RESERVED.fullmatch(name.split(".")[0].rstrip(" "))
        and len(name.encode("utf-16-le")) <= 510
    )


def copy_portable(source, destination, relative, skipped):
    destination.mkdir()
    children = sorted(source.iterdir())
    counts = {}
    for child in children:
        key = child.name.casefold()
        counts[key] = counts.get(key, 0) + 1
    for child in children:
        current = relative / child.name
        if current == KEY_ARCHIVE:
            skipped.append((current, "NixOS recovery key archive"))
        elif child.is_symlink():
            skipped.append((current, "symbolic link"))
        elif not windows_name(child.name) or counts[child.name.casefold()] > 1:
            skipped.append((current, "Windows filename or case conflict"))
        elif child.is_dir():
            copy_portable(child, destination / child.name, current, skipped)
        elif child.is_file():
            copied = destination / child.name
            shutil.copyfile(child, copied)
            stat = child.stat()
            os.utime(copied, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        else:
            skipped.append((current, "special Linux file"))


def main():
    parser = argparse.ArgumentParser(description="Export portable files from a sh1m3ji Restic snapshot.")
    parser.add_argument("drive", type=Path, help="Root of an existing Windows-readable restore volume")
    parser.add_argument("--snapshot", default="latest", help="Restic snapshot ID or latest")
    parser.add_argument("--scratch", type=Path, help="Linux filesystem for temporary Restic restores")
    parser.add_argument("--repo", default=os.environ.get("RESTIC_REPOSITORY"))
    parser.add_argument("--password-file", type=Path)
    parser.add_argument("--identity-age-key", type=Path, help="Age key for exporting saved Codex, SSH, and PGP state")
    args = parser.parse_args()
    if args.snapshot != "latest" and not re.fullmatch("[0-9a-fA-F]{8,64}", args.snapshot):
        parser.error("--snapshot needs an ID or latest")

    drive = args.drive.resolve(strict=True)
    destination = drive / "RinRestore"
    if destination.exists() or destination.is_symlink():
        parser.error("RinRestore already exists. Move it out of the drive root before exporting again.")
    manifest_path = CONFIG.parent.parent / "backup" / "manifest.nix"
    backup = json.loads(subprocess.check_output(
        ["nix-instantiate", "--eval", "--strict", "--json", str(manifest_path)]
    ))
    command = ["restic", "--repo", args.repo or backup["repository"]]
    if args.password_file:
        command += ["--password-file", str(args.password_file)]
    elif not any(os.environ.get(name) for name in ("RESTIC_PASSWORD", "RESTIC_PASSWORD_FILE", "RESTIC_PASSWORD_COMMAND")):
        command += ["--password-file", "/run/secrets/rin/restic-password"]
    environment = os.environ.copy()
    config_home = Path(environment.get("XDG_CONFIG_HOME", Path.home() / ".config"))
    environment.setdefault("RCLONE_CONFIG", str(config_home / "rclone" / "rclone.conf"))
    environment.setdefault("RCLONE_TPSLIMIT", "8")
    environment.setdefault("RCLONE_TPSLIMIT_BURST", "8")

    query = ["snapshots", "--host", backup["hostname"], "--json"]
    if args.snapshot != "latest":
        query.append(args.snapshot)
    snapshots = json.loads(subprocess.check_output(command + query, env=environment))
    matches = [item for item in snapshots if item["hostname"] == backup["hostname"]]
    if not matches:
        parser.error("No matching sh1m3ji snapshot.")
    snapshot = max(matches, key=lambda item: datetime.fromisoformat(item["time"]))["id"]
    folders = tuple(json.loads((CONFIG / "restore-folders.json").read_text()))
    paths = {f"{LINUX_HOME}/{folder}": folder for folder in folders}
    inventory = subprocess.check_output(command + ["ls", "--json", snapshot, LINUX_HOME], env=environment)
    available = set()
    for line in inventory.splitlines():
        entry = json.loads(line)
        if entry.get("type") == "dir" and entry.get("path") in paths:
            available.add(paths[entry["path"]])
    if not available:
        parser.error("None of the configured folders appear in this snapshot.")

    skipped = []
    with tempfile.TemporaryDirectory(prefix=".rin-restore-", dir=drive) as stage_dir:
        stage = Path(stage_dir) / "RinRestore"
        stage.mkdir()
        for folder in folders:
            if folder not in available:
                print(f"{folder} is absent from this snapshot.")
                continue
            with tempfile.TemporaryDirectory(prefix="rin-restic-", dir=args.scratch) as restored:
                restore = ["restore", f"{snapshot}:{LINUX_HOME}/{folder}", "--target", restored, "--verify"]
                if folder == "Documents":
                    restore += ["--exclude", f"/{KEY_ARCHIVE.relative_to(folder)}"]
                subprocess.run(command + restore, env=environment, check=True)
                copy_portable(Path(restored), stage / folder, Path(folder), skipped)
        if skipped:
            with (stage / "skipped-files.txt").open("w", encoding="utf-8") as report:
                for path, reason in skipped:
                    report.write(f"{str(path)!r} ({reason})\n")
        if args.identity_age_key:
            with tempfile.TemporaryDirectory(prefix="rin-identities-", dir=args.scratch) as identity_scratch:
                archive = Path(identity_scratch) / "migration-keys.tar.age"
                with archive.open("xb") as output:
                    subprocess.run(command + ["dump", snapshot, f"{LINUX_HOME}/{KEY_ARCHIVE}"],
                                   env=environment, stdout=output, check=True)
                export_identities(archive, args.identity_age_key, stage / "rin-identities.zip.age")
        metadata = {"version": 1, "snapshot": snapshot, "folders": sorted(available)}
        (stage / "rin-restore.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
        stage.rename(destination)

    print(f"Snapshot {snapshot[:12]} exported to {destination}")
    if skipped:
        print(f"See skipped-files.txt for {len(skipped)} incompatible or excluded entries.")


if __name__ == "__main__":
    main()
