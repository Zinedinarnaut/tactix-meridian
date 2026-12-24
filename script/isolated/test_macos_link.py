"""Check the Mach-O versions reported by the linker without launching Meridian."""
from pathlib import Path
import unittest
from unittest.mock import patch

import build


class MacOSLinkTests(unittest.TestCase):
    def verify(self, minimum="14.0", sdk="27.3", platform="MACOS", required="14.0"):
        result = f"""Atlas:
Load command 11
      cmd LC_BUILD_VERSION
 platform {platform}
    minos {minimum}
      sdk {sdk}
   ntools 1
     tool LD
  version 27200.0
"""
        with patch.object(build, "output", side_effect=["27.3\n", result]):
            build.verify_macos_link(Path("Atlas"), required)

    def test_app_and_optional_renderer_have_distinct_minimums(self):
        self.verify()
        self.verify(minimum="15.0", required="15.0")

    def test_deployment_target_used_as_sdk(self):
        with self.assertRaises(RuntimeError):
            self.verify(sdk="14.0")

    def test_stale_helper_or_incorrect_target(self):
        for changes in ({"sdk": "27.2"}, {"platform": "IOS"}, {"minimum": "27.3"}):
            with self.subTest(changes=changes), self.assertRaises(RuntimeError):
                self.verify(**changes)


if __name__ == "__main__":
    unittest.main()
