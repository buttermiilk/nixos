#!/usr/bin/env python3
"""Exercise tools/portable/sh1m3ji_portable.py against throwaway restic repositories and keys."""

import importlib.util
import json
import os
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("portable", sys.argv[1])
portable = importlib.util.module_from_spec(spec)
spec.loader.exec_module(portable)


def check(condition, message):
    if not condition:
        raise SystemExit(f"portable-state check failed: {message}")


def write(path, text, mode=None):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if mode is not None:
        os.chmod(path, mode)


def run_tool(*args):
    return portable.main([str(argument) for argument in args])


def run_tool_legacy_locale(*args):
    """Like Windows without UTF-8 mode: the locale cannot decode names, so restic output must not depend on it."""
    env = dict(os.environ, LC_ALL="C", LANG="C", PYTHONCOERCECLOCALE="0", PYTHONUTF8="0")
    command = [sys.executable, "-I", "-X", "utf8=0", sys.argv[1], *map(str, args)]
    return subprocess.run(command, env=env, check=False).returncode


def manifest_for(linux_home):
    return {
        "version": 1,
        "linuxHome": str(linux_home),
        "hosts": {"linux": "sh1m3ji", "windows": "sh1m3ji-windows"},
        "items": [
            {
                "id": "documents",
                "linux": "Documents",
                "windows": {"base": "Documents"},
                "exclude": ["/Dev/**/target"],
            },
            {"id": "downloads", "linux": "Downloads", "windows": {"base": "Downloads"}},
            {
                "id": "codex-auth",
                "linux": ".codex/auth.json",
                "windows": {"base": "Profile", "path": ".codex/auth.json"},
                "secret": True,
            },
            {
                "id": "ssh-company",
                "sops": '["rin"]["ssh"]["company"]',
                "windows": {"base": "Profile", "path": ".ssh/company"},
                "secret": True,
            },
        ],
    }


def test_validation(work):
    good = manifest_for("/home/rin")
    portable.validate_manifest(good)
    bad_cases = {
        "parent path": {"id": "x", "linux": "../etc"},
        "absolute path": {"id": "x", "linux": "/etc"},
        "unknown key": {"id": "x", "linux": "a", "extra": 1},
        "unanchored exclude": {"id": "x", "linux": "a", "exclude": ["target"]},
        "bad base": {"id": "x", "linux": "a", "windows": {"base": "Desktop"}},
        "sops without windows": {"id": "x", "sops": '["a"]'},
        "linux and sops": {"id": "x", "linux": "a", "sops": '["a"]', "windows": {"base": "Profile"}},
        "no source": {"id": "x", "windows": {"base": "Profile"}},
    }
    for name, item in bad_cases.items():
        manifest = manifest_for("/home/rin")
        manifest["items"] = [item]
        try:
            portable.validate_manifest(manifest)
        except portable.PortableError:
            continue
        raise SystemExit(f"portable-state check failed: manifest with {name} was accepted")
    duplicate = manifest_for("/home/rin")
    duplicate["items"].append(dict(duplicate["items"][0]))
    try:
        portable.validate_manifest(duplicate)
        raise SystemExit("portable-state check failed: duplicate ids accepted")
    except portable.PortableError:
        pass
    path = work / "manifest.json"
    path.write_text(json.dumps(good))
    check(run_tool("validate", "--manifest", path) == 0, "valid manifest rejected by CLI")


def test_windows_names():
    root = "/s/Documents"
    nodes = [
        {"path": f"{root}/ok.txt", "type": "file"},
        {"path": f"{root}/a:b", "type": "file"},
        {"path": f"{root}/CON.txt", "type": "file"},
        {"path": f"{root}/trail. ", "type": "file"},
        {"path": f"{root}/Case.txt", "type": "file"},
        {"path": f"{root}/case.txt", "type": "file"},
        {"path": f"{root}/Straße", "type": "file"},
        {"path": f"{root}/Strasse", "type": "file"},
        {"path": f"{root}/link", "type": "symlink"},
        {"path": f"{root}/bad*dir", "type": "dir"},
        {"path": f"{root}/bad*dir/inner.txt", "type": "file"},
        {"path": f"{root}/$HOME.txt", "type": "file"},
    ]
    patterns, reasons = portable.windows_exclusions(root, nodes, "/")
    check(set(reasons) == {"a:b", "CON.txt", "trail. ", "Case.txt", "case.txt", "link", "bad*dir"},
          f"unexpected Windows exclusions: {sorted(reasons)}")
    check("/trail.?" in patterns and "/bad?dir" in patterns, f"patterns not escaped: {patterns}")
    check(not any("inner" in pattern for pattern in patterns), "nested entry excluded twice")


def test_find_key(work, env):
    key = work / "keys" / "real.txt"
    key.parent.mkdir()
    subprocess.run(["age-keygen", "-pq", "-o", key], check=True, capture_output=True, env=env)
    recipient = subprocess.run(["age-keygen", "-y", key], check=True, capture_output=True, text=True,
                               env=env).stdout.strip()
    check(recipient.startswith("age1pq1"), "expected a post-quantum recipient")
    secrets = work / "secrets.yaml"
    write(secrets, f"sops:\n    age:\n        - recipient: {recipient}\n          enc: x\n")
    other = work / "other.yaml"
    write(other, "sops:\n    age:\n        - recipient: age1pq1notthisone\n")

    drive = work / "drive"
    plain = drive.joinpath(*portable.KEY_RELATIVE)
    plain.parent.mkdir(parents=True)
    plain.write_bytes(key.read_bytes())
    output = work / "unlocked.txt"
    check(run_tool("find-key", "--secrets-file", secrets, "--output", output, "--search-root", drive) == 0,
          "plain recovery key was not accepted")
    check(output.read_bytes() == key.read_bytes(), "unlocked key differs")
    check(stat.S_IMODE(output.stat().st_mode) == 0o600, "unlocked key is not private")
    check(run_tool("find-key", "--secrets-file", other, "--output", output, "--search-root", drive) != 0,
          "key accepted for the wrong SOPS recipients")
    check(not output.exists(), "rejected key was left behind")
    check(run_tool("find-key", "--secrets-file", secrets, "--output", output,
                   "--search-root", work / "empty") != 0, "missing key not reported")

    # A wrapped key is handed to age; a stand-in age records the call.
    plain.unlink()
    wrapped = plain.with_name(plain.name + ".age")
    wrapped.write_bytes(portable.AGE_HEADER + b"\n-> scrypt stand-in\n")
    fake_age = work / "fake-age"
    write(fake_age, f"#!/bin/sh\n[ \"$1\" = --decrypt ] || exit 9\ncp {key} \"$3\"\n", 0o755)
    check(run_tool("find-key", "--secrets-file", secrets, "--output", output, "--search-root", drive,
                   "--age", fake_age) == 0, "wrapped key flow failed")
    check(output.read_bytes() == key.read_bytes(), "wrapped key not decrypted through age")


def restic(env, *args, **kwargs):
    return subprocess.run(["restic", *map(str, args)], check=True, capture_output=True, text=True,
                          env=env, **kwargs).stdout


def test_restore(work, env):
    env = dict(env, RESTIC_REPOSITORY=str(work / "repo"), RESTIC_PASSWORD="fixture-only")
    os.environ.update({key: env[key] for key in ("RESTIC_REPOSITORY", "RESTIC_PASSWORD")})
    restic(env, "init")

    linux_home = work / "linux" / "home" / "rin"
    write(linux_home / "Documents/Dev/p/src/a.rs", "old source\n")
    write(linux_home / "Documents/Dev/p/target/b.o", "linux build output\n")
    write(linux_home / "Documents/linux-only.txt", "removed by the newer Windows copy\n")
    write(linux_home / "Documents/a:b", "colon\n")
    write(linux_home / "Documents/CON.txt", "reserved\n")
    os.symlink("/nix/store/nowhere", linux_home / "Documents/link")
    write(linux_home / "Downloads/kept.txt", "only Linux has Downloads\n")
    write(linux_home / ".codex/auth.json", "linux-token\n", 0o600)
    restic(env, "backup", "--host", "sh1m3ji", "--tag", "os:linux", "--time", "2026-01-01 00:00:00", linux_home)

    profile = work / "win" / "C" / "Users" / "Rin"
    write(profile / "Documents/Dev/p/src/a.rs", "new source from Windows\n")
    write(profile / "Documents/new.txt", "written on Windows\n")
    write(profile / ".codex/auth.json", "windows-token\n")
    write(profile / portable.INDEX_RELATIVE, json.dumps({
        "version": 1,
        "items": {"documents": f"{profile}/Documents", "codex-auth": f"{profile}/.codex/auth.json"},
    }))
    for path in profile.rglob("*"):
        os.chmod(path, 0o777 if path.is_dir() else 0o666)
    restic(env, "backup", "--host", "sh1m3ji-windows", "--tag", f"os:windows,profile:{profile}",
           "--time", "2026-02-01 00:00:00", profile)

    snapshots = json.loads(restic(env, "snapshots", "--json", "--host", "sh1m3ji"))
    base = snapshots[0]["id"]
    manifest = work / "restore-manifest.json"
    manifest.write_text(json.dumps(manifest_for(linux_home)))

    # NixOS reinstall: whole Linux snapshot first, then newer Windows items on top.
    target = work / "target" / "home" / "rin"
    restic(env, "restore", f"{base}:{linux_home}", "--target", target)
    check(run_tool("restore", "--os", "linux", "--manifest", manifest, "--home", target,
                   "--base-snapshot", base, "--dry-run") == 0, "dry run failed")
    check((target / ".codex/auth.json").read_text() == "linux-token\n", "dry run changed files")
    check(run_tool("restore", "--os", "linux", "--manifest", manifest, "--home", target,
                   "--base-snapshot", base) == 0, "Linux overlay restore failed")
    check((target / "Documents/new.txt").read_text() == "written on Windows\n", "newer Windows file missing")
    check((target / "Documents/Dev/p/src/a.rs").read_text() == "new source from Windows\n",
          "newer Windows edit not applied")
    check(not (target / "Documents/linux-only.txt").exists(), "item was merged instead of replaced")
    check((target / "Documents/Dev/p/target/b.o").exists(), "excluded local build output was deleted")
    check((target / "Downloads/kept.txt").exists(), "item absent from Windows was disturbed")
    check((target / ".codex/auth.json").read_text() == "windows-token\n", "newer Windows file item not applied")
    check(stat.S_IMODE((target / ".codex/auth.json").stat().st_mode) == 0o600, "secret item not 0600")
    check(stat.S_IMODE((target / "Documents/new.txt").stat().st_mode) == 0o644,
          "Windows-origin file kept 0666")
    check(stat.S_IMODE((target / "Documents").stat().st_mode) == 0o755, "Windows-origin directory kept 0777")

    # Windows install: everything comes from the newest snapshot of either OS, minus NTFS-hostile names.
    windows_root = work / "windows-root"
    check(run_tool("restore", "--os", "windows", "--manifest", manifest, "--home", target,
                   "--windows-root", windows_root) == 0, "Windows restore failed")
    documents = windows_root / "Documents"
    check((documents / "new.txt").exists(), "Windows copy of Documents not chosen")
    check((windows_root / "Downloads/kept.txt").exists(), "Linux-only-snapshot item not restored on Windows")
    check((windows_root / "Profile/.codex/auth.json").read_text() == "windows-token\n", "newest token not chosen")
    check(not (windows_root / "Profile/.ssh/company").exists(), "SOPS item restored without a key")

    # A Linux-origin tree on Windows drops NTFS-hostile names and build outputs. Non-ASCII names
    # (Á is C3 81; 0x81 is undefined in cp1252) once made Windows' restic listing come back empty.
    write(linux_home / "Documents/Tài liệu/Ảnh Á.txt", "non-ASCII name\n")
    restic(env, "backup", "--host", "sh1m3ji", "--tag", "os:linux", "--time", "2026-03-01 00:00:00", linux_home)
    check(run_tool_legacy_locale("restore", "--os", "windows", "--manifest", manifest, "--home", target,
                                 "--windows-root", windows_root) == 0, "Windows restore from Linux failed")
    check((documents / "Tài liệu/Ảnh Á.txt").read_text(encoding="utf-8") == "non-ASCII name\n",
          "non-ASCII name not restored")
    check((documents / "linux-only.txt").exists(), "newer Linux copy not chosen")
    for name in ("a:b", "CON.txt", "link", "Dev/p/target"):
        check(not os.path.lexists(documents / name), f"{name} restored onto Windows")
    check((documents / "Dev/p/src/a.rs").read_text() == "old source\n", "Linux copy incomplete")
    check(not (documents / "new.txt").exists(), "stale Windows file kept after newer Linux restore")

    # Windows backup: refused before a restore, then indexed so Linux can pick it up.
    fresh = work / "fresh-windows"
    write(fresh / "Documents/fresh.txt", "empty install\n")
    check(run_tool("windows-backup", "--manifest", manifest, "--windows-root", fresh) != 0,
          "backup of a never-restored install was allowed")
    check((windows_root / "Profile" / portable.RESTORED_MARKER).exists(), "Windows restore left no marker")
    write(documents / "Dev/p/target/out.o", "Windows build output\n")
    write(documents / "from-windows.txt", "edited on Windows\n")
    check(run_tool("windows-backup", "--manifest", manifest, "--windows-root", windows_root) == 0,
          "Windows backup failed")
    latest = json.loads(restic(env, "snapshots", "--json", "--host", "sh1m3ji-windows", "--latest", "1"))[-1]
    check(f"profile:{(windows_root / 'Profile').resolve()}" in latest["tags"], f"profile tag missing: {latest['tags']}")
    listing = restic(env, "ls", latest["id"])
    check("from-windows.txt" in listing, "Windows backup missed a Documents file")
    check("out.o" not in listing, "Windows backup included an excluded build output")
    # Profile extras ride along as a safety net; tool state and OneDrive do not.
    for name in ("Desktop/note.txt", "Music/song.txt", ".cache/blob", "OneDrive/synced.txt"):
        write(windows_root / "Profile" / name, f"{name}\n")
    check(run_tool("windows-backup", "--manifest", manifest, "--windows-root", windows_root) == 0,
          "Windows backup with extras failed")
    latest = json.loads(restic(env, "snapshots", "--json", "--host", "sh1m3ji-windows", "--latest", "1"))[-1]
    listing = restic(env, "ls", latest["id"])
    check("note.txt" in listing and "song.txt" in listing, "profile extras were not backed up")
    check("blob" not in listing and "synced.txt" not in listing, "dot-folder or OneDrive backed up as an extra")
    index = json.loads((windows_root / "Profile" / portable.INDEX_RELATIVE).read_text())
    check(sorted(path.rsplit("/", 1)[1] for path in index["extras"]) == ["Desktop", "Music"],
          f"unexpected extras: {index['extras']}")
    check(run_tool("restore", "--os", "linux", "--manifest", manifest, "--home", target,
                   "--base-snapshot", base) == 0, "Linux restore from the Windows backup failed")
    check((target / "Documents/from-windows.txt").read_text() == "edited on Windows\n",
          "Linux did not pick up the Windows backup")
    check(not (target / "Desktop").exists() and not (target / "Music").exists(), "profile extras restored on Linux")
    # Names Windows cannot hold were never in its copy; the Linux files must survive the mirror.
    for name in ("a:b", "CON.txt"):
        check((target / "Documents" / name).exists(), f"Linux-only name {name} deleted by a Windows restore")
    check((target / "Documents/link").is_symlink(), "Linux symlink deleted by a Windows restore")
    # Windows folder metadata is neither carried to Linux nor deleted on Windows.
    write(documents / "desktop.ini", "[.ShellClassInfo]\n")
    check(run_tool("windows-backup", "--manifest", manifest, "--windows-root", windows_root) == 0,
          "second Windows backup failed")
    latest = json.loads(restic(env, "snapshots", "--json", "--host", "sh1m3ji-windows", "--latest", "1"))[-1]
    check("desktop.ini" not in restic(env, "ls", latest["id"]), "desktop.ini was backed up")
    restic(env, "backup", "--host", "sh1m3ji", "--tag", "os:linux", "--time", "2030-01-01 00:00:00", linux_home)
    check(run_tool("restore", "--os", "windows", "--manifest", manifest, "--home", target,
                   "--windows-root", windows_root) == 0, "Windows restore over existing metadata failed")
    check((documents / "desktop.ini").exists(), "Windows restore deleted desktop.ini")

    # Exercise the shared `rclone serve restic` loopback daemon and its CLI flags against a local remote.
    rclone_conf = work / "rclone.conf"
    rclone_conf.write_text("[local]\ntype = local\n", encoding="utf-8")
    rclone_root = work / "rclone-windows-root"
    prev_repo = os.environ["RESTIC_REPOSITORY"]
    prev_rclone = os.environ.get("RCLONE_CONFIG")
    os.environ["RESTIC_REPOSITORY"] = f"rclone:local:{work / 'repo'}"
    os.environ["RCLONE_CONFIG"] = str(rclone_conf)
    try:
        check(run_tool("restore", "--os", "windows", "--manifest", manifest, "--home", target,
                       "--windows-root", rclone_root) == 0, "rclone loopback restore failed")
        check((rclone_root / "Documents/Dev/p/src/a.rs").read_text() == "old source\n",
              "rclone loopback restore missed Documents content")
    finally:
        os.environ["RESTIC_REPOSITORY"] = prev_repo
        if prev_rclone is None:
            os.environ.pop("RCLONE_CONFIG", None)
        else:
            os.environ["RCLONE_CONFIG"] = prev_rclone


def main():
    with tempfile.TemporaryDirectory(prefix="portable-check-") as directory:
        work = Path(directory)
        os.environ.update(XDG_CACHE_HOME=str(work / "cache"), HOME=str(work / "home"))
        env = dict(os.environ)
        test_validation(work)
        test_windows_names()
        test_find_key(work, env)
        test_restore(work, env)
    print("portable-state check passed")


if __name__ == "__main__":
    main()
