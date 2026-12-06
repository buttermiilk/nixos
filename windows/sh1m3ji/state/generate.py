#!/usr/bin/env python3
"""Build the Windows desired-state document from Nix-derived values and the checked WinUtil tweaks.

Runs in a Nix build. Output: JSON read by apply_state.py on Windows."""

import argparse
import json
import re
import sys

TOGGLE = re.compile(r"^- \[[xX]\] .*\(`(WPF\w+)`\)\s*(on|off)?\s*$")
TWEAKS = re.compile(r"\$sync\.configs\.tweaks = @'\r?\n(.*?)\r?\n'@", re.S)
HIVES = {"HKLM": "HKLM", "HKCU": "HKCU", "HKEY_LOCAL_MACHINE": "HKLM", "HKEY_CURRENT_USER": "HKCU"}
TYPES = {"DWord", "QWord", "String", "ExpandString", "MultiString"}
SERVICE_TYPES = {"Automatic", "AutomaticDelayedStart", "Manual", "Disabled"}


def registry_value(path, name, kind, value, source):
    hive, _, key = path.partition(":\\")
    if hive not in HIVES or not key:
        raise ValueError(f"{source}: unsupported registry path {path!r}")
    entry = {"hive": HIVES[hive], "key": key, "name": name, "source": source}
    if value == "<RemoveEntry>" or value is None:
        entry["remove"] = True
        return entry
    if kind not in TYPES:
        raise ValueError(f"{source}: unsupported registry type {kind!r}")
    entry["type"] = kind
    entry["value"] = int(value) if kind in ("DWord", "QWord") else value
    return entry


def winutil_entries(script_text, tweaks_md, preferences):
    match = TWEAKS.search(script_text)
    if not match:
        raise ValueError("the WinUtil script has no tweak definitions")
    catalog = json.loads(match.group(1))
    registry, services = [], []
    for line in tweaks_md.splitlines():
        found = TOGGLE.match(line)
        if not found:
            continue
        name, state = found.groups()
        if name in preferences:
            # Preferences: a switch with an explicit on/off state.
            if state is None:
                raise ValueError(f"{name}: a checked preference needs 'on' or 'off'")
            for setting in preferences[name]:
                value = setting[state]
                kind = "DWord" if isinstance(value, int) else "String"
                registry.append(registry_value(setting["path"], setting["name"], kind, value, name))
        elif name in catalog:
            for setting in catalog[name].get("registry", []):
                registry.append(registry_value(setting["Path"], setting["Name"], setting["Type"], setting["Value"], name))
            for service in catalog[name].get("service", []):
                if service["StartupType"] not in SERVICE_TYPES:
                    raise ValueError(f"{name}: unsupported startup type {service['StartupType']!r}")
                services.append({"name": service["Name"], "startupType": service["StartupType"], "source": name})
        # Anything else (the O&O launcher, one-time scripts) is not declarative state.
    return registry, services


def shared_entries(shared):
    registry = []
    if "dark" in shared:
        light = 0 if shared["dark"] else 1
        for name in ("AppsUseLightTheme", "SystemUsesLightTheme"):
            registry.append(registry_value("HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
                                           name, "DWord", light, "nix:theme"))
    return registry


def merge(*groups, key):
    """Later groups win; within one group the last entry for a key wins."""
    merged = {}
    for group in groups:
        for entry in group:
            merged.pop(key(entry), None)
            merged[key(entry)] = entry
    return list(merged.values())


def override_entries(overrides):
    """Values settled between WinUtil and the O&O preset (see overrides.json); they win."""
    return [registry_value(entry["path"], entry["name"], entry["type"], entry["value"], "override")
            for entry in overrides.get("registry", [])]


def build(shared, script_text, tweaks_md, preferences, overrides=None):
    registry, services = winutil_entries(script_text, tweaks_md, preferences)
    registry = merge(registry, shared_entries(shared), override_entries(overrides or {}),
                     key=lambda entry: (entry["hive"], entry["key"].lower(), entry["name"].lower()))
    services = merge(services, key=lambda entry: entry["name"].lower())
    state = {"version": 1, "registry": registry, "services": services}
    for name in ("timeZone", "culture", "languages", "jsonFiles"):
        if name in shared:
            state[name] = shared[name]
    return state


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--shared", required=True, help="JSON of values derived from the Nix configuration")
    parser.add_argument("--winutil", required=True, help="the pinned WinUtil release script")
    parser.add_argument("--tweaks", required=True, help="winutil-tweaks.md")
    parser.add_argument("--preferences", required=True, help="winutil-preferences.json")
    parser.add_argument("--overrides", help="overrides.json: values reconciled between WinUtil and O&O")
    parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    with open(args.shared, encoding="utf-8") as stream:
        shared = json.load(stream)
    with open(args.winutil, encoding="utf-8-sig") as stream:
        script_text = stream.read()
    with open(args.tweaks, encoding="utf-8") as stream:
        tweaks_md = stream.read()
    with open(args.preferences, encoding="utf-8") as stream:
        preferences = json.load(stream)
    overrides = {}
    if args.overrides:
        with open(args.overrides, encoding="utf-8") as stream:
            overrides = json.load(stream)
    state = build(shared, script_text, tweaks_md, preferences, overrides)
    with open(args.output, "w", encoding="utf-8") as stream:
        json.dump(state, stream, indent=2)
        stream.write("\n")
    print(f"{len(state['registry'])} registry values, {len(state['services'])} services", file=sys.stderr)


if __name__ == "__main__":
    main()
