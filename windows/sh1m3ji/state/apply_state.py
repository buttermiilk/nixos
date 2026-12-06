#!/usr/bin/env python3
"""Bring Windows settings back to the declared state (desired-state.json, generated from Nix).

Run elevated as Rin by the "\\RinSetup\\Apply settings" task at sign-in and daily. Stdlib only.
Writes a status file the tray reads, so a reverted setting can be announced."""

import argparse
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys

SERVICE_START = {2: "Automatic", 3: "Manual", 4: "Disabled"}
SC_START = {"Automatic": "auto", "AutomaticDelayedStart": "delayed-auto", "Manual": "demand", "Disabled": "disabled"}


class StateError(Exception):
    pass


class WindowsBackend:
    """The real system. Every method is small so the logic above it can be tested with a fake."""

    def __init__(self):
        import winreg
        self.winreg = winreg
        self.hives = {"HKLM": winreg.HKEY_LOCAL_MACHINE, "HKCU": winreg.HKEY_CURRENT_USER}
        self.types = {"DWord": winreg.REG_DWORD, "QWord": winreg.REG_QWORD, "String": winreg.REG_SZ,
                      "ExpandString": winreg.REG_EXPAND_SZ, "MultiString": winreg.REG_MULTI_SZ}
        self.names = {number: name for name, number in self.types.items()}

    def read_value(self, hive, key, name):
        try:
            with self.winreg.OpenKey(self.hives[hive], key, 0, self.winreg.KEY_READ | self.winreg.KEY_WOW64_64KEY) as handle:
                value, kind = self.winreg.QueryValueEx(handle, name)
        except FileNotFoundError:
            return None
        return self.names.get(kind, f"type{kind}"), value

    def write_value(self, hive, key, name, kind, value):
        access = self.winreg.KEY_SET_VALUE | self.winreg.KEY_WOW64_64KEY
        with self.winreg.CreateKeyEx(self.hives[hive], key, 0, access) as handle:
            self.winreg.SetValueEx(handle, name, 0, self.types[kind], value)

    def delete_value(self, hive, key, name):
        access = self.winreg.KEY_SET_VALUE | self.winreg.KEY_WOW64_64KEY
        with self.winreg.OpenKey(self.hives[hive], key, 0, access) as handle:
            self.winreg.DeleteValue(handle, name)

    def service_start(self, name):
        key = f"SYSTEM\\CurrentControlSet\\Services\\{name}"
        start = self.read_value("HKLM", key, "Start")
        if start is None:
            return None
        delayed = self.read_value("HKLM", key, "DelayedAutostart")
        if start[1] == 2 and delayed and delayed[1] == 1:
            return "AutomaticDelayedStart"
        return SERVICE_START.get(start[1], f"start{start[1]}")

    def set_service_start(self, name, start):
        run(["sc.exe", "config", name, "start=", SC_START[start]])

    def time_zone(self):
        return run(["tzutil", "/g"]).strip()

    def set_time_zone(self, zone):
        run(["tzutil", "/s", zone])

    def culture(self):
        return powershell("(Get-Culture).Name").strip()

    def set_culture(self, culture):
        powershell(f"Set-Culture -CultureInfo '{culture}'")

    def languages(self):
        # The cmdlet emits its list as one pipeline object: enumerate it through a variable, and
        # keep the JSON an array even for a single language.
        text = powershell("$list = Get-WinUserLanguageList; $items = @(foreach ($language in $list) { [pscustomobject]@{ "
                          "tag = $language.LanguageTag; inputs = @($language.InputMethodTips) } }); "
                          "ConvertTo-Json -InputObject $items -Depth 3 -Compress")
        found = json.loads(text) if text.strip() else []
        return found if isinstance(found, list) else [found]

    def set_languages(self, languages):
        # Passed as JSON on stdin: no quoting of tags or GUIDs on a command line.
        script = ("$wanted = [Console]::In.ReadToEnd() | ConvertFrom-Json; "
                  "$list = New-WinUserLanguageList $wanted[0].tag; $list[0].InputMethodTips.Clear(); "
                  "foreach ($tip in $wanted[0].inputs) { $list[0].InputMethodTips.Add($tip) }; "
                  "foreach ($language in @($wanted | Select-Object -Skip 1)) { $list.Add($language.tag); "
                  "$entry = $list[$list.Count - 1]; $entry.InputMethodTips.Clear(); "
                  "foreach ($tip in $language.inputs) { $entry.InputMethodTips.Add($tip) } }; "
                  "Set-WinUserLanguageList $list -Force")
        powershell(script, stdin=json.dumps(languages))

    def run_program(self, command):
        run(command)


def run(command, stdin=None):
    result = subprocess.run(command, input=stdin, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        raise StateError(f"{command[0]} failed ({result.returncode}): {(result.stderr or result.stdout).strip()}")
    return result.stdout


def powershell(script, stdin=None):
    return run(["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script], stdin=stdin)


def expand(path):
    """Expand %NAME% the way Windows does, on any platform (tests run on Linux)."""
    return re.sub(r"%(\w+)%", lambda match: os.environ.get(match.group(1), match.group(0)), path)


def describe(entry):
    return f"{entry['hive']}\\{entry['key']}\\{entry['name']}"


def same_languages(current, wanted):
    normalize = lambda languages: [(item["tag"].lower(), sorted(tip.lower() for tip in item["inputs"]))  # noqa: E731
                                   for item in languages]
    return normalize(current) == normalize(wanted)


def json_pointer_get(document, path):
    for part in path:
        if not isinstance(document, dict) or part not in document:
            return None
        document = document[part]
    return document


def json_pointer_set(document, path, value):
    for part in path[:-1]:
        document = document.setdefault(part, {})
    document[path[-1]] = value


def apply(state, backend, check_only=False):
    """Return (changes, errors). With check_only, changes lists drift without fixing it."""
    changes, errors = [], []

    def attempt(description, action):
        if check_only:
            changes.append(description)
            return
        try:
            action()
            changes.append(description)
        except (OSError, StateError) as error:
            errors.append(f"{description}: {error}")

    for entry in state.get("registry", []):
        try:
            current = backend.read_value(entry["hive"], entry["key"], entry["name"])
        except OSError as error:
            errors.append(f"{describe(entry)}: {error}")
            continue
        if entry.get("remove"):
            if current is not None:
                attempt(f"removed {describe(entry)}",
                        lambda entry=entry: backend.delete_value(entry["hive"], entry["key"], entry["name"]))
        elif current != (entry["type"], entry["value"]):
            attempt(f"set {describe(entry)} = {entry['value']}",
                    lambda entry=entry: backend.write_value(entry["hive"], entry["key"], entry["name"],
                                                            entry["type"], entry["value"]))
    for service in state.get("services", []):
        current = backend.service_start(service["name"])
        if current is None:
            continue  # not installed on this edition/build
        if current != service["startupType"]:
            attempt(f"service {service['name']} start {current} -> {service['startupType']}",
                    lambda service=service: backend.set_service_start(service["name"], service["startupType"]))
    for name, read, write in (("timeZone", backend.time_zone, backend.set_time_zone),
                              ("culture", backend.culture, backend.set_culture)):
        if name not in state:
            continue
        try:
            current = read()
        except StateError as error:
            errors.append(f"{name}: {error}")
            continue
        if current.lower() != state[name].lower():
            attempt(f"{name} {current} -> {state[name]}", lambda write=write, value=state[name]: write(value))
    if "languages" in state:
        try:
            current = backend.languages()
            if not same_languages(current, state["languages"]):
                attempt("keyboard languages " + ", ".join(item["tag"] for item in state["languages"]),
                        lambda: backend.set_languages(state["languages"]))
        except (StateError, ValueError, KeyError, TypeError, AttributeError) as error:
            errors.append(f"languages: {error!r}")
    for item in state.get("jsonFiles", []):
        path = Path(expand(item["path"]))
        if not path.is_file():
            continue  # the application is not installed (yet)
        try:
            document = json.loads(path.read_text(encoding="utf-8-sig"))
        except (OSError, ValueError) as error:
            errors.append(f"{path.name}: unreadable ({error})")
            continue
        if json_pointer_get(document, item["pointer"]) != item["value"]:
            def write_json(path=path, document=document, item=item):
                json_pointer_set(document, item["pointer"], item["value"])
                path.write_text(json.dumps(document, indent=4) + "\n", encoding="utf-8")
            attempt(f"{path.name} {'/'.join(item['pointer'])} = {item['value']}", write_json)
    return changes, errors


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--state", required=True, help="desired-state.json")
    parser.add_argument("--status", help="where to write the result for the tray")
    parser.add_argument("--oosu", nargs=2, metavar=("EXE", "CFG"), help="re-apply this O&O ShutUp10++ preset first")
    parser.add_argument("--check", action="store_true", help="report drift without changing anything")
    args = parser.parse_args(argv)
    state = json.loads(Path(args.state).read_text(encoding="utf-8"))
    if state.get("version") != 1:
        raise SystemExit("unsupported desired-state version")
    backend = WindowsBackend()
    errors = []
    if args.oosu and not args.check:
        try:
            # O&O first: if its preset overlaps a declared value, the declared value wins below.
            backend.run_program([args.oosu[0], args.oosu[1], "/quiet"])
        except (OSError, StateError) as error:
            errors.append(f"O&O ShutUp10++: {error}")
    try:
        changes, more_errors = apply(state, backend, check_only=args.check)
        errors += more_errors
    except Exception as error:  # noqa: BLE001 - always leave a status the tray can report
        changes = []
        errors.append(f"unexpected failure: {error!r}")
    for line in changes:
        print(("drift: " if args.check else "") + line)
    for line in errors:
        print("error: " + line, file=sys.stderr)
    if args.status and not args.check:
        status = {"finished": datetime.datetime.now().astimezone().isoformat(), "changes": changes, "errors": errors}
        Path(args.status).parent.mkdir(parents=True, exist_ok=True)
        Path(args.status).write_text(json.dumps(status, indent=2) + "\n", encoding="utf-8")
    print(f"{len(changes)} change(s), {len(errors)} error(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
