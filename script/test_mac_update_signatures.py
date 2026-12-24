#!/usr/bin/env python3
"""Exercise official Sparkle publishing with a disposable, in-memory test key.

No production Keychain item is accessed or exported. This never installs an app.
"""
import base64
import contextlib
import io
from pathlib import Path
import plistlib
import secrets
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

import mac_updates as updates


class SparkleSignatureIntegrationTests(unittest.TestCase):
    def test_signed_publisher_round_trip_and_tampering(self):
        if not (updates.SDK / "bin/generate_appcast").is_file():
            self.skipTest("Resolve the pinned Sparkle SDK first.")
        with tempfile.TemporaryDirectory(prefix="atlas-sparkle-test-") as directory:
            root = Path(directory)
            # CryptoKit derives the public key without exposing the test seed.
            helper = root / "public-key.swift"
            helper.write_text('''import Foundation
import CryptoKit
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let text = String(data: input, encoding: .utf8), let seed = Data(base64Encoded: text) else { exit(1) }
let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
print(key.publicKey.rawRepresentation.base64EncodedString())
''')
            subprocess.run(["swiftc", str(helper), "-o", str(root / "public-key")], check=True, capture_output=True)
            seed = base64.b64encode(secrets.token_bytes(32)).decode()
            public = subprocess.run([str(root / "public-key")], input=seed, text=True,
                                    capture_output=True, check=True).stdout.strip()
            key_file = root / "public.pub"
            key_file.write_text(public + "\n")
            original_run = updates.run

            def ephemeral_run(args):
                args = [str(arg) for arg in args]
                if Path(args[0]).name in ("generate_appcast", "sign_update"):
                    index = args.index("--account")
                    args[index:index + 2] = ["--ed-key-file", "-"]
                    result = subprocess.run(args, input=seed + "\n", text=True, capture_output=True)
                    if result.returncode:
                        raise updates.ReleaseError("The disposable signing test was rejected.")
                    return result.stdout
                return original_run(args)

            with (patch.object(updates, "PUBLIC_KEY", key_file),
                  patch.object(updates, "keychain_public_key", return_value=public),
                  patch.object(updates, "run", side_effect=ephemeral_run)):
                app = root / "TACTIX Meridian.app"
                (app / "Contents/MacOS").mkdir(parents=True)
                original_run(["/bin/cp", "/usr/bin/true", app / "Contents/MacOS/Atlas"])
                info = {"CFBundleIdentifier": "com.ziz.native-atlas", "CFBundleExecutable": "Atlas",
                        "CFBundleName": "TACTIX Meridian", "CFBundlePackageType": "APPL",
                        "CFBundleVersion": "19", "CFBundleShortVersionString": "0.13.0",
                        "LSMinimumSystemVersion": "14.0", "CTOSAccountServiceURL": "https://updates.example"}
                path = app / "Contents/Info.plist"
                path.write_bytes(plistlib.dumps(info))
                updates.configure(path)
                updates.stage_framework(app)
                original_run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", app])
                output = root / "public"
                with contextlib.redirect_stdout(io.StringIO()):
                    updates.publish(app, output, "https://updates.example")
                self.assertEqual({entry.name for entry in output.iterdir()}, {"appcast.xml", "Atlas-19.zip"})
                feed = output / "appcast.xml"
                archive = output / "Atlas-19.zip"
                signed_feed = feed.read_bytes()
                item = ET.fromstring(signed_feed).find("./channel/item/enclosure")
                signature = item.get(f"{{{updates.SPARKLE_XML}}}edSignature")
                # Keep the byte count unchanged, so actual signature verification
                # (not merely signed-length checking) must reject this edit.
                self.assertIn(b"<title>TACTIX Meridian</title>", signed_feed)
                feed.write_bytes(signed_feed.replace(b"<title>TACTIX Meridian</title>", b"<title>Other</title>", 1))
                with self.assertRaises(updates.ReleaseError):
                    ephemeral_run([updates.tool("sign_update"), "--account", updates.KEYCHAIN_ACCOUNT, "--verify", feed])
                altered = bytearray(archive.read_bytes())
                altered[-1] ^= 1
                archive.write_bytes(altered)
                with self.assertRaises(updates.ReleaseError):
                    ephemeral_run([updates.tool("sign_update"), "--account", updates.KEYCHAIN_ACCOUNT,
                                   "--verify", archive, signature])


if __name__ == "__main__":
    unittest.main()
