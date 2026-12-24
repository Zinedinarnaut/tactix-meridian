from copy import deepcopy
from datetime import datetime, timedelta, timezone
import hashlib
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import mac_website_passkey_signing as signing

TEAM = "APPLETEAM1"
PREFIX = "APPIDBASE1"
CERT = b"fixture certificate"
HASH = hashlib.sha1(CERT).hexdigest().upper()
NAME = "Apple Development: Fixture"
IDENTITIES = f'  1) {HASH} "{NAME}"\n     1 valid identities found\n'
NOW = datetime.now(timezone.utc).replace(microsecond=0)


class SigningTests(unittest.TestCase):
    def setUp(self):
        now = NOW.replace(tzinfo=None)
        self.profile = {
            "Platform": ["OSX"],
            "TeamIdentifier": [TEAM],
            "ApplicationIdentifierPrefix": [PREFIX],
            "ExpirationDate": now + timedelta(days=1),
            "CreationDate": now - timedelta(days=1),
            "DeveloperCertificates": [CERT],
            "Entitlements": {
                signing.APP_ID: f"{PREFIX}.{signing.BUNDLE_ID}",
                signing.TEAM_ID: TEAM,
                signing.CAPABILITY: True,
                "com.apple.security.get-task-allow": True,
                "com.apple.security.app-sandbox": True,
            },
        }

    def test_exact_profile_limits_entitlements_to_app_identity_team_and_passkeys(self):
        fingerprint, certificate, claims = signing.identity_in_profile(self.profile, TEAM, HASH.lower(), IDENTITIES, NOW)
        self.assertEqual((fingerprint, certificate), (HASH, CERT))
        self.assertEqual(claims, {
            signing.APP_ID: f"{PREFIX}.{signing.BUNDLE_ID}", signing.TEAM_ID: TEAM, signing.CAPABILITY: True,
        })

    def test_explicit_invalid_mac_profile_fields_fail_closed(self):
        cases = (
            (self.profile | {"Platform": ["iOS"]}, "macOS"),
            (self.profile | {"TeamIdentifier": ["OTHERTEAM1"]}, "different Apple team"),
            (self.profile | {"ApplicationIdentifierPrefix": ["OTHERTEAM1"]}, "exact macOS TACTIX Meridian App ID"),
            (self.profile | {"ExpirationDate": NOW.replace(tzinfo=None)}, "expired"),
            (self.profile | {"CreationDate": (NOW + timedelta(hours=1)).replace(tzinfo=None)}, "not yet valid"),
            (self.profile | {"DeveloperCertificates": [b"other certificate"]}, "does not belong"),
        )
        for profile, reason in cases:
            with self.subTest(reason=reason), self.assertRaisesRegex(signing.SigningError, reason):
                signing.identity_in_profile(profile, TEAM, NAME, IDENTITIES, NOW)
        for key, value in ((signing.APP_ID, f"{PREFIX}.com.ziz.*"), (signing.TEAM_ID, "OTHERTEAM1"),
                           (signing.CAPABILITY, 1)):
            profile = deepcopy(self.profile)
            profile["Entitlements"][key] = value
            with self.subTest(key=key), self.assertRaises(signing.SigningError):
                signing.identity_in_profile(profile, TEAM, NAME, IDENTITIES, NOW)

    def test_ad_hoc_or_ambiguous_identity_fails_closed(self):
        for identity, available in (("-", IDENTITIES), ("Apple Development", IDENTITIES),
                                    (NAME, IDENTITIES + f'  2) {"F"*40} "{NAME}"\n')):
            with self.subTest(identity=identity), self.assertRaises(signing.SigningError):
                signing.identity_in_profile(self.profile, TEAM, identity, available, NOW)

    def test_decode_matches_exact_input_and_rejects_wrong_certificate_team(self):
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / "explicit.provisionprofile"
            source.write_bytes(b"original CMS fixture bytes")

            def tools(*args, input_bytes=None):
                if args[1] == "cms":
                    self.assertEqual(Path(args[-1]).read_bytes(), source.read_bytes())
                    return subprocess.CompletedProcess(args, 0, stdout=plistlib.dumps(self.profile))
                if args[1] == "find-identity":
                    return subprocess.CompletedProcess(args, 0, stdout=IDENTITIES.encode())
                self.assertEqual(input_bytes, CERT)
                return subprocess.CompletedProcess(args, 0, stdout=b"subject=OU=OTHERTEAM1,CN=Fixture")

            with patch.object(signing, "command", side_effect=tools), self.assertRaisesRegex(
                signing.SigningError, "certificate belongs to a different team"
            ):
                signing.preflight(source, TEAM, NAME)

    def test_top_level_alone_receives_entitlements_and_bundle_is_verified(self):
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / "TACTIX Meridian.app"
            contents = app / "Contents"
            contents.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": signing.BUNDLE_ID}))
            embedded = contents / "embedded.provisionprofile"
            raw = b"original CMS fixture bytes"
            _, _, claims = signing.identity_in_profile(self.profile, TEAM, HASH, IDENTITIES, NOW)
            applied = []

            def tools(*args, input_bytes=None):
                if "--entitlements" in args and "--sign" in args:
                    self.assertNotIn("--deep", args)
                    self.assertEqual(embedded.read_bytes(), raw)
                    applied.append(plistlib.loads(Path(args[args.index("--entitlements") + 1]).read_bytes()))
                if "--verify" in args:
                    self.assertIn("--strict", args)
                return subprocess.CompletedProcess(args, 0, stdout=plistlib.dumps(claims),
                                                   stderr=f"TeamIdentifier={TEAM}\n".encode())

            with patch.object(signing, "command", side_effect=tools) as mock:
                signing.sign_bundle(app, raw, HASH, claims)
                self.assertEqual(applied, [claims])
                self.assertIn("--deep", mock.call_args_list[0].args)
                self.assertEqual(mock.call_count, 5)


if __name__ == "__main__":
    unittest.main()
