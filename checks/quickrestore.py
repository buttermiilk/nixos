#!/usr/bin/env python3
"""Unit tests for the quickrestore renderer, PowerShell script, and R2 publisher."""

import base64
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


QUICKRESTORE_DIR = Path(sys.argv[1])
UPSTREAM_FILE = Path(sys.argv[2])
SECRETS_FILE = Path(sys.argv[3])
RENDERED_FILE = Path(sys.argv[4]) if len(sys.argv) > 4 else None

render = load_module("quickrestore_render", QUICKRESTORE_DIR / "render.py")
publish = load_module("quickrestore_publish", QUICKRESTORE_DIR / "publish.py")


class FakeResponse(io.BytesIO):
    def __init__(self, body, content_type="text/plain; charset=utf-8"):
        super().__init__(body)
        self.headers = {"Content-Type": content_type}

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()


class QuickRestoreRenderTests(unittest.TestCase):
    def setUp(self):
        self.template = (QUICKRESTORE_DIR / "Quick-Restore-Osu.ps1").read_text(encoding="utf-8")
        self.upstream = json.loads(UPSTREAM_FILE.read_text(encoding="utf-8"))
        self.secrets_bytes = SECRETS_FILE.read_bytes()

    def test_rendered_script_has_no_placeholders_and_roundtrips_secrets(self):
        rendered = (
            RENDERED_FILE.read_text(encoding="utf-8")
            if RENDERED_FILE
            else render.render_script(
                self.template,
                self.upstream,
                self.secrets_bytes,
                repository="rclone:gdrive:NixBackups/sh1m3ji",
                linux_host="sh1m3ji",
            )
        )
        self.assertEqual(render.PLACEHOLDER_RE.findall(rendered), [])
        self.assertFalse(rendered.startswith("\ufeff"), "rendered script must not have a UTF-8 BOM")
        self.assertTrue(rendered.isascii(), "rendered script should stay pure ASCII for PS 5.1 irm | iex safety")
        self.assertIn("rclone:gdrive:NixBackups/sh1m3ji", rendered)
        self.assertIn("/home/rin/Documents/osu", rendered)

        for tool in render.REQUIRED_TOOLS:
            pin = self.upstream["windows-backup-tools"][tool]
            self.assertIn(pin["url"], rendered)
            self.assertIn(pin["sha256"], rendered)

        match = re.search(r"\$SecretsYamlBase64 = @'\n(.*?)\n'@", rendered, re.DOTALL)
        self.assertIsNotNone(match, "embedded secrets base64 block not found")
        decoded = base64.b64decode(re.sub(r"\s+", "", match.group(1)))
        self.assertEqual(decoded, self.secrets_bytes)

    def test_powershell_51_compatibility_guardrails(self):
        # Strip embedded C# Add-Type blocks and check pure PowerShell sections.
        ps_only = re.sub(r"Add-Type\b.*?^'@", "", self.template, flags=re.DOTALL | re.MULTILINE)
        self.assertNotIn("#Requires -RunAsAdministrator", ps_only)
        self.assertNotIn("??", ps_only, "PowerShell 7 null-coalescing operator is invalid in PS 5.1")
        self.assertNotIn(".ArgumentList", ps_only, "ProcessStartInfo.ArgumentList does not exist in .NET Framework 4.x")
        # Brace balance sanity across the whole file (ignoring literal '{' / '}' chars).
        stripped = self.template.replace("'{'", "''").replace("'}'", "''")
        self.assertEqual(stripped.count("{"), stripped.count("}"))

    def test_rejects_bad_pins_and_unencrypted_secrets(self):
        bad_upstream = json.loads(json.dumps(self.upstream))
        bad_upstream["windows-backup-tools"]["age"]["url"] = "http://insecure.example/age.zip"
        with self.assertRaises(ValueError):
            render.render_script(self.template, bad_upstream, self.secrets_bytes, "rclone:a:b", "sh1m3ji")

        with self.assertRaises(ValueError):
            render.render_script(self.template, self.upstream, b"plaintext: secret\n", "rclone:a:b", "sh1m3ji")


class QuickRestorePublishTests(unittest.TestCase):
    def setUp(self):
        self.config = {
            "endpoint": "https://" + "a" * 32 + ".r2.cloudflarestorage.com",
            "bucket": "nixos",
            "access_key_id": "key-id",
            "secret_access_key": "secret-key",
        }

    def test_resolve_configuration_from_env(self):
        env = {
            "R2_ENDPOINT": self.config["endpoint"] + "/",
            "R2_BUCKET": self.config["bucket"],
            "AWS_ACCESS_KEY_ID": self.config["access_key_id"],
            "AWS_SECRET_ACCESS_KEY": self.config["secret_access_key"],
        }
        resolved = publish.resolve_configuration(env)
        self.assertEqual(resolved, self.config)

    def test_resolve_configuration_rejects_bad_endpoint(self):
        env = {
            "R2_ENDPOINT": "https://example.com",
            "R2_BUCKET": "nixos",
            "AWS_ACCESS_KEY_ID": "id",
            "AWS_SECRET_ACCESS_KEY": "secret",
        }
        with self.assertRaises(ValueError):
            publish.resolve_configuration(env)

    def test_publish_sets_text_plain_and_verifies_download(self):
        body = b"& { Write-Host 'ok' }\n"
        expected_sha = hashlib.sha256(body).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            script = Path(tmp) / "quickrestore.ps1"
            script.write_bytes(body)
            with patch.object(publish.subprocess, "run") as run_mock, patch.object(
                publish, "urlopen", return_value=FakeResponse(body, "text/plain; charset=utf-8")
            ):
                url, digest = publish.publish(script, self.config)
            self.assertEqual(url, "https://nixos.mewo.eu.org/quickrestore")
            self.assertEqual(digest, expected_sha)
            cmd = run_mock.call_args.args[0]
            self.assertIn("--content-type", cmd)
            self.assertIn("text/plain; charset=utf-8", cmd)
            self.assertIn("--cache-control", cmd)
            self.assertIn("s3://nixos/quickrestore", cmd)

    def test_verify_download_rejects_wrong_content_type_or_hash(self):
        body = b"hello"
        sha = hashlib.sha256(body).hexdigest()
        with patch.object(publish, "urlopen", return_value=FakeResponse(body, "application/octet-stream")):
            with self.assertRaises(ValueError):
                publish.verify_download("https://nixos.mewo.eu.org/quickrestore", sha)
        with patch.object(publish, "urlopen", return_value=FakeResponse(b"other", "text/plain; charset=utf-8")):
            with self.assertRaises(ValueError):
                publish.verify_download("https://nixos.mewo.eu.org/quickrestore", sha)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(0 if result.wasSuccessful() else 1)
