"""Product identity should change independently of stored data and browser handlers."""
import plistlib
import unittest

import build
import daily


class ProductIdentityTests(unittest.TestCase):
    def setUp(self):
        self.info = plistlib.loads(build.MANIFEST.read_bytes())

    def test_mac_product_and_parent(self):
        self.assertEqual(self.info["CFBundleName"], "TACTIX Meridian")
        self.assertEqual(self.info["CFBundleDisplayName"], self.info["CFBundleName"])
        self.assertIn("TACTIX Engineering", self.info["NSHumanReadableCopyright"])
        self.assertEqual(daily.APP.name, self.info["CFBundleName"] + ".app")
        self.assertEqual(daily.CANDIDATE.name, daily.APP.name)
        icon = build.ROOT / "Assets/Brand" / (self.info["CFBundleIconFile"] + ".icns")
        self.assertTrue(icon.read_bytes().startswith(b"icns"))

    def test_shared_publisher_credit(self):
        phone = plistlib.loads((build.ROOT / "iOS/Config/Info.plist").read_bytes())
        self.assertIn("TACTIX Engineering", phone["NSHumanReadableCopyright"])
        self.assertEqual(phone["CFBundleDisplayName"], "Meridian")
        for name in ("TACTIX-Engineering.png", "PublisherCredit.png"):
            with (build.ROOT / "Assets/Brand" / name).open("rb") as image:
                self.assertEqual(image.read(8), b"\x89PNG\r\n\x1a\n")

    def test_existing_identity_and_handlers_are_preserved(self):
        self.assertEqual(self.info["CFBundleIdentifier"], "com.ziz.native-atlas")
        self.assertEqual(self.info["CFBundleExecutable"], "Atlas")
        schemes = {value for item in self.info["CFBundleURLTypes"] for value in item["CFBundleURLSchemes"]}
        self.assertTrue({"http", "https", "atlas-auth"} <= schemes)
        documents = {value for item in self.info["CFBundleDocumentTypes"] for value in item["LSItemContentTypes"]}
        self.assertTrue({"public.html", "public.xhtml"} <= documents)
