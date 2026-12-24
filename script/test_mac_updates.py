#!/usr/bin/env python3
"""Security checks for release preparation without accessing any Keychain item."""
import base64
import os
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import mac_updates as updates


class MacReleasePreparationTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.key = self.root / "public.pub"
        self.key.write_text(base64.b64encode(bytes([42] * 32)).decode() + "\n")
        self.public_key_patch = patch.object(updates, "PUBLIC_KEY", self.key)
        self.public_key_patch.start()
        self.addCleanup(self.public_key_patch.stop)
        self.addCleanup(self.temporary.cleanup)

    def info(self):
        return {"CFBundleIdentifier": "com.ziz.native-atlas", "CFBundleVersion": "19",
                "CFBundleShortVersionString": "0.13.0", "CTOSAccountServiceURL": "https://updates.example"}

    def configured_info(self):
        path = self.root / "Info.plist"
        path.write_bytes(plistlib.dumps(self.info()))
        with patch.dict(os.environ, {}, clear=True):
            updates.configure(path)
        return plistlib.loads(path.read_bytes())

    def test_plaintext_credentials_queries_fragments_and_ports_are_rejected(self):
        for address in ["http://updates.example", "https://user:password@updates.example",
                        "https://updates.example?key=secret", "https://updates.example#fragment",
                        "https://updates.example:444", "https://updates.example:invalid", "file:///tmp/a"]:
            with self.subTest(address=address), self.assertRaises(updates.ReleaseError):
                updates.secure_url(address)

    def test_signed_feed_cannot_silently_fall_back_to_unsigned(self):
        info = self.configured_info()
        self.assertIs(info["SURequireSignedFeed"], True)
        self.assertIs(info["SUVerifyUpdateBeforeExtraction"], True)
        self.assertEqual(info["SUSignedFeedFailureExpirationInterval"], 0)
        self.assertIs(info["SUEnableSystemProfiling"], False)
        self.assertIs(info["SUAutomaticallyUpdate"], False)
        self.assertEqual(updates.validate_bundle(info, "https://updates.example"), ("19", "0.13.0"))

    def test_weakened_verification_wrong_application_and_key_mismatch_fail(self):
        valid = self.configured_info()
        mutations = {"SURequireSignedFeed": False, "SUVerifyUpdateBeforeExtraction": False,
                     "SUSignedFeedFailureExpirationInterval": 20, "CFBundleIdentifier": "unrelated.app",
                     "SUPublicEDKey": base64.b64encode(bytes([43] * 32)).decode(),
                     "CFBundleVersion": "../../private"}
        for key, value in mutations.items():
            with self.subTest(key=key), self.assertRaises(updates.ReleaseError):
                updates.validate_bundle(valid | {key: value}, "https://updates.example")

    def test_releases_cannot_change_the_trusted_origin(self):
        with self.assertRaises(updates.ReleaseError):
            updates.validate_bundle(self.configured_info(), "https://other.example")
        path = self.root / "Other.plist"
        path.write_bytes(plistlib.dumps(self.info()))
        with patch.dict(os.environ, {"ATLAS_UPDATE_FEED_URL": "https://updates.example/account/feed.xml"}):
            with self.assertRaises(updates.ReleaseError):
                updates.configure(path)

    def test_existing_release_directory_is_immutable_before_reading_app_or_keychain(self):
        output = self.root / "release"
        output.mkdir()
        marker = output / "appcast.xml"
        marker.write_text("previous signed feed")
        with patch.object(updates, "keychain_public_key") as keychain:
            with self.assertRaises(updates.ReleaseError):
                updates.publish(self.root / "missing.app", output, "https://updates.example")
            keychain.assert_not_called()
        self.assertEqual(marker.read_text(), "previous signed feed")

    def test_init_does_not_silently_rotate_the_trust_key(self):
        old = self.key.read_text()
        other = base64.b64encode(bytes([43] * 32)).decode()
        with patch.object(updates, "keychain_public_key", return_value=other):
            with self.assertRaises(updates.ReleaseError):
                updates.init_key()
        self.assertEqual(self.key.read_text(), old)


if __name__ == "__main__":
    unittest.main()
