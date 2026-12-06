#!/usr/bin/env python3
"""Check the Windows desired-state generator and the applier's drift logic with a fake system."""

import importlib.util
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.dont_write_bytecode = True
STATE = Path(sys.argv.pop(1))


def load(name):
    spec = importlib.util.spec_from_file_location(name, STATE / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


generate, applier = load("generate"), load("apply_state")

WINUTIL = """
$sync.configs.tweaks = @'
{
  "WPFTweaksTelemetry": {
    "registry": [
      {"Path": "HKCU:\\\\Software\\\\Ads", "Name": "Enabled", "Value": "0", "Type": "DWord"},
      {"Path": "HKLM:\\\\SOFTWARE\\\\Policies\\\\X", "Name": "Gone", "Value": "<RemoveEntry>", "Type": "DWord"}
    ],
    "service": [{"Name": "DiagTrack", "StartupType": "Disabled"}],
    "InvokeScript": ["one-time"]
  },
  "WPFTweaksUnchecked": {"registry": [{"Path": "HKCU:\\\\Software\\\\No", "Name": "N", "Value": "1", "Type": "DWord"}]}
}
'@
"""
TWEAKS = """- [x] Telemetry - Disable (`WPFTweaksTelemetry`)
- [ ] Unchecked (`WPFTweaksUnchecked`)
- [x] Dark Theme for Windows (`WPFToggleDarkMode`) off
- [x] Open O&O (`WPFOOSUbutton`)
"""
PREFERENCES = {"WPFToggleDarkMode": [
    {"path": "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
     "name": "AppsUseLightTheme", "on": 0, "off": 1}]}


class GenerateTest(unittest.TestCase):
    def test_checked_tweaks_preferences_and_nix_values(self):
        state = generate.build({"dark": True, "timeZone": "SE Asia Standard Time"}, WINUTIL, TWEAKS, PREFERENCES)
        names = {entry["name"]: entry for entry in state["registry"]}
        self.assertEqual(names["Enabled"], {"hive": "HKCU", "key": "Software\\Ads", "name": "Enabled",
                                            "source": "WPFTweaksTelemetry", "type": "DWord", "value": 0})
        self.assertTrue(names["Gone"]["remove"])
        self.assertNotIn("N", names, "unchecked tweak applied")
        # The Nix theme wins over the WinUtil preference for the same value.
        self.assertEqual((names["AppsUseLightTheme"]["value"], names["AppsUseLightTheme"]["source"]), (0, "nix:theme"))
        self.assertEqual(state["services"], [{"name": "DiagTrack", "startupType": "Disabled",
                                              "source": "WPFTweaksTelemetry"}])
        self.assertEqual(state["timeZone"], "SE Asia Standard Time")

    def test_overrides_win_over_winutil_and_nix(self):
        overrides = {"registry": [{"path": "HKCU:\\Software\\Ads", "name": "Enabled", "type": "DWord", "value": 7}]}
        state = generate.build({}, WINUTIL, TWEAKS, PREFERENCES, overrides)
        entry = next(entry for entry in state["registry"] if entry["name"] == "Enabled")
        self.assertEqual((entry["value"], entry["source"]), (7, "override"))

    def test_checked_preference_needs_a_state(self):
        with self.assertRaises(ValueError):
            generate.build({}, WINUTIL, "- [x] Dark (`WPFToggleDarkMode`)\n", PREFERENCES)


class FakeWindows:
    def __init__(self):
        self.registry = {}
        self.services = {"DiagTrack": "Automatic"}
        self.zone, self.culture_name = "UTC", "en-US"
        self.language_list = [{"tag": "en-US", "inputs": ["0409:00000409"]}]
        self.calls = []

    def read_value(self, hive, key, name):
        return self.registry.get((hive, key.lower(), name.lower()))

    def write_value(self, hive, key, name, kind, value):
        self.calls.append("write")
        self.registry[(hive, key.lower(), name.lower())] = (kind, value)

    def delete_value(self, hive, key, name):
        self.calls.append("delete")
        del self.registry[(hive, key.lower(), name.lower())]

    def service_start(self, name):
        return self.services.get(name)

    def set_service_start(self, name, start):
        self.services[name] = start

    def time_zone(self):
        return self.zone

    def set_time_zone(self, zone):
        self.zone = zone

    def culture(self):
        return self.culture_name

    def set_culture(self, culture):
        self.culture_name = culture

    def languages(self):
        return self.language_list

    def set_languages(self, languages):
        self.language_list = [dict(item) for item in languages]


STATE_DOC = {
    "version": 1,
    "registry": [
        {"hive": "HKCU", "key": "Software\\Ads", "name": "Enabled", "type": "DWord", "value": 0},
        {"hive": "HKLM", "key": "SOFTWARE\\X", "name": "Gone", "remove": True},
    ],
    "services": [{"name": "DiagTrack", "startupType": "Disabled"}, {"name": "NotOnThisEdition", "startupType": "Disabled"}],
    "timeZone": "SE Asia Standard Time",
    "culture": "en-US",
    "languages": [{"tag": "en-US", "inputs": ["0409:00000409"]},
                  {"tag": "vi-VN", "inputs": ["042A:{C2CB2CF0-AF47-413E-9780-8BC3A3C16068}{5FB02EC5-0A77-4684-B4FA-DEF8A2195628}"]}],
}


class ApplyTest(unittest.TestCase):
    def test_drift_is_fixed_once_then_steady(self):
        system = FakeWindows()
        system.registry[("HKLM", "software\\x", "gone")] = ("DWord", 1)
        changes, errors = applier.apply(STATE_DOC, system)
        self.assertEqual(errors, [])
        self.assertEqual(len(changes), 5, changes)  # value, removal, service, time zone, languages
        self.assertEqual(system.registry[("HKCU", "software\\ads", "enabled")], ("DWord", 0))
        self.assertNotIn(("HKLM", "software\\x", "gone"), system.registry)
        self.assertEqual((system.services["DiagTrack"], system.zone), ("Disabled", "SE Asia Standard Time"))
        self.assertEqual(applier.apply(STATE_DOC, system), ([], []), "a second run changed something")

    def test_wrong_type_counts_as_drift(self):
        system = FakeWindows()
        system.registry[("HKCU", "software\\ads", "enabled")] = ("String", "0")
        changes, _ = applier.apply({"version": 1, "registry": STATE_DOC["registry"][:1]}, system)
        self.assertEqual(len(changes), 1)

    def test_check_only_reports_without_changing(self):
        system = FakeWindows()
        changes, _ = applier.apply(STATE_DOC, system, check_only=True)
        self.assertTrue(changes)
        self.assertEqual(system.calls, [])
        self.assertEqual(system.zone, "UTC")

    def test_one_failure_does_not_stop_the_rest(self):
        system = FakeWindows()
        def broken(*args):
            raise OSError("access denied")
        system.write_value = broken
        changes, errors = applier.apply(STATE_DOC, system)
        self.assertEqual(len(errors), 1)
        self.assertEqual(system.zone, "SE Asia Standard Time")

    def test_json_file_value_only_when_the_app_is_installed(self):
        with tempfile.TemporaryDirectory() as directory:
            settings = Path(directory) / "settings.json"
            item = {"path": "%TESTDIR%/settings.json", "pointer": ["profiles", "defaults", "font", "face"], "value": "Mono"}
            document = {"version": 1, "jsonFiles": [item]}
            with patch.dict(os.environ, {"TESTDIR": directory}):
                self.assertEqual(applier.apply(document, FakeWindows()), ([], []))
                settings.write_text(json.dumps({"profiles": {"defaults": {}}, "other": 1}))
                changes, errors = applier.apply(document, FakeWindows())
                self.assertEqual((len(changes), errors), (1, []))
                written = json.loads(settings.read_text())
                self.assertEqual((written["profiles"]["defaults"]["font"]["face"], written["other"]), ("Mono", 1))
                self.assertEqual(applier.apply(document, FakeWindows()), ([], []))


class CommittedStateTest(unittest.TestCase):
    def test_committed_document_is_well_formed(self):
        state = json.loads((STATE / "desired-state.json").read_text())
        self.assertEqual(state["version"], 1)
        for entry in state["registry"]:
            self.assertIn(entry["hive"], ("HKLM", "HKCU"))
            self.assertTrue(entry.get("remove") or entry["type"] in generate.TYPES, entry)


unittest.main()
