"""Verify the signed Mac service settings independently of the phone build."""
import json
import os
from pathlib import Path
import plistlib
import shutil
import tempfile
import unittest
from unittest.mock import patch

import build


class MacEndpointTests(unittest.TestCase):
    feed_path = "/v1/browser/updates/macos/appcast.xml"
    shared = "https://original.example.invalid"
    gateway = "https://api.tactix.engineering"

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        for name in ("script/configure_account_origin.py", "script/mac_updates.py",
                     "Resources/Updates/mac-ed25519.pub"):
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(build.ROOT / name, target)
        private = self.root / ".private"
        private.mkdir()
        self.phone = private / "account-service.json"
        self.phone.write_text(json.dumps({"url": self.shared}))
        self.mac = private / "mac-account-service.json"
        self.mac.write_text(json.dumps({"url": self.gateway,
                                       "updateFeedURL": self.shared + self.feed_path}))

    def configure(self, **env):
        manifest = self.root / "Info.plist"
        manifest.write_bytes(build.MANIFEST.read_bytes())
        original = self.phone.read_bytes()
        with patch.object(build, "ROOT", self.root), patch.dict(os.environ, env, clear=True):
            build.configure_mac_endpoints(manifest)
            self.assertEqual(dict(os.environ), env)
        self.assertEqual(self.phone.read_bytes(), original)
        result = plistlib.loads(manifest.read_bytes())
        self.assertTrue(result["SURequireSignedFeed"])
        self.assertTrue(result["SUVerifyUpdateBeforeExtraction"])
        self.assertFalse(result["CTOSAccountServiceIsTemporary"])
        return result["CTOSAccountServiceURL"], result["SUFeedURL"]

    def test_mac_only_switch_keeps_signed_feed(self):
        self.assertEqual(self.configure(), (self.gateway, self.shared + self.feed_path))

    def test_explicit_settings_take_precedence(self):
        url = "https://override.example.invalid"
        self.assertEqual(self.configure(CTOS_ACCOUNT_SERVICE_URL=url), (url, url + self.feed_path))
        self.assertEqual(self.configure(ATLAS_UPDATE_FEED_URL=url + self.feed_path),
                         (self.gateway, url + self.feed_path))

    def test_missing_mac_profile_uses_shared_origin(self):
        self.mac.unlink()
        self.assertEqual(self.configure(), (self.shared, self.shared + self.feed_path))

    def test_incomplete_mac_profile_cannot_silently_change_feed(self):
        self.mac.write_text(json.dumps({"url": self.gateway}))
        with self.assertRaises(ValueError):
            self.configure()
