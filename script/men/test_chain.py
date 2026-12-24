"""Exercise pinning and accidental bypass protections with disposable files."""
import json
from pathlib import Path
import tempfile
import unittest

from chain import plan
from stage import HELPER, private_file, stage


class ChainTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.client = Path(tmp.name)
        self.pair = "oracle-syd"
        self.relay = "192.168.10.7"
        self.exit = {"address": "1.1.1.1", "base_port": 48520, "direct": True}
        (self.client / self.pair).mkdir(mode=0o700)
        private_file(self.client / self.pair / "routes.json", json.dumps({"peers": [self.exit]}).encode())
        self.original = [{"address": self.relay, "base_port": 48520}, dict(self.exit, pair=self.pair)]
        self.source = self.client / "routes.json"
        private_file(self.source, json.dumps({"peers": self.original}).encode() + b"\n")

    def test_only_pinned_cloud_identity_via_private_relay(self):
        before, after, expected = plan(self.client, self.relay, self.pair)
        self.assertEqual(expected, "1.1.1.1")
        self.assertEqual(before, self.source.read_bytes())
        self.assertTrue(before.endswith(b"\n"))
        self.assertEqual(json.loads(after), {"peers": [
            {"address": self.relay, "base_port": 48524, "pair": self.pair}
        ]})
        self.source.write_bytes(after)
        self.assertEqual(plan(self.client, self.relay, self.pair), (after, after, expected))
        with tempfile.TemporaryDirectory() as d, self.assertRaisesRegex(ValueError, "bypass"):
            stage(HELPER, self.client, Path(d) / "next", "100.64.0.1", oracle="100.64.0.2")

    def test_no_extra_or_partial_routes(self):
        for routes in (self.original[:1], self.original + self.original,
                       [self.original[0], dict(self.original[1], lanes=["browser"])],
                       [self.original[0], dict(self.original[1], address="8.8.8.8")]):
            self.source.write_text(json.dumps({"peers": routes}))
            with self.assertRaises(ValueError):
                plan(self.client, self.relay, self.pair)

    def test_no_unsafe_paths_or_endpoints(self):
        for relay, pair in (("1.1.1.1", self.pair), ("127.0.0.1", self.pair),
                            (self.relay, "../outside"), (self.relay, "")):
            with self.assertRaises(ValueError):
                plan(self.client, relay, pair)
        self.source.chmod(0o644)
        with self.assertRaises(ValueError):
            plan(self.client, self.relay, self.pair)


if __name__ == "__main__":
    unittest.main()
