"""Exercise the proposed Mac configuration with disposable pairings only."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from stage import HELPER, ROOT, stage

DIRECT_HELPER = ROOT / "Rust/atlas-men/target/release/atlas-men"


class StageTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.out = self.root / "proposal"
        self.client = self.root / "home/client"
        self.client.parent.mkdir(mode=0o700)
        subprocess.run([HELPER, "pair", "--dir", self.client.parent,
                        "--address", "192.168.10.5", "--port", "48520"], check=True)
        self.routes = self.client / "routes.json"
        # Whitespace matters because MEN ties revision history to the exact file.
        self.original = self.routes.read_bytes() + b"\n"
        self.routes.write_bytes(self.original)

    def prepare(self, mac="100.90.1.1", syd="100.90.1.2", mel="100.90.1.3"):
        stage(HELPER, self.client, self.out, mac, syd, mel)

    @unittest.skipUnless(DIRECT_HELPER.is_file(), "Build atlas-men --release for direct pairing")
    def test_direct_oracle_cli_marks_only_new_peer(self):
        # Only generate credentials and inspect files. Never launch a client.
        mac, server = "1.1.1.1", "8.8.8.8"
        subprocess.run([sys.executable, "-B", Path(__file__).with_name("stage.py"), self.out,
                        "--client", self.client, "--helper", DIRECT_HELPER, "--direct",
                        "--mac", mac, "--oracle", server], check=True)
        self.assertEqual(self.original, self.routes.read_bytes())
        self.assertEqual(self.original, (self.out / "routes.previous.json").read_bytes())
        proposal = json.loads((self.out / "routes.next.json").read_bytes())
        self.assertEqual(json.loads(self.original)["peers"] + [
            {"address": server, "base_port": 48520, "pair": "oracle-syd", "direct": True}
        ], proposal["peers"])
        pair = self.out / "oracle-syd"
        local = json.loads((pair / "client/routes.json").read_bytes())
        self.assertEqual([{"address": server, "base_port": 48520, "direct": True}], local["peers"])
        self.assertEqual(12, len(list((pair / "gateway").iterdir())))
        self.assertNotIn(mac, json.dumps(proposal))

    def test_direct_requires_distinct_public_addresses_and_oracle(self):
        for invalid in ("0.0.0.0", "127.0.0.1", "10.0.0.2", "100.90.1.1", "169.254.169.254",
                        "172.16.1.1", "192.168.1.1", "192.0.0.54", "192.88.99.1", "198.18.1.1",
                        "203.0.113.4", "224.0.0.1", "255.255.255.255", "::1", "1.1.1.1"):
            for mac, server in ((invalid, "1.1.1.1"), ("1.1.1.1", invalid)):
                with self.subTest(mac=mac, server=server), self.assertRaises(ValueError):
                    stage(HELPER, self.client, self.out, mac, oracle=server, direct=True)
        with self.assertRaises(ValueError):
            stage(HELPER, self.client, self.out, "1.1.1.1", "100.90.1.2", "100.90.1.3", direct=True)
        with self.assertRaises(ValueError):
            stage(HELPER, self.client, self.out, "1.1.1.1", oracle="8.8.8.8")
        self.assertFalse(self.out.exists())
        self.assertEqual(self.original, self.routes.read_bytes())

    def test_oracle_cli_preserves_home_and_allows_another_vm_later(self):
        mac = "100.90.1.1"
        prior = self.original
        for i, name in enumerate(("oracle-syd", "oracle-syd-2"), start=2):
            addr = f"100.90.1.{i}"
            proposal = self.root / f"proposal-{i}"
            params = [] if i == 2 else ["--name", name]
            subprocess.run([sys.executable, "-B", Path(__file__).with_name("stage.py"),
                            proposal, "--client", self.client, "--mac", mac, "--oracle", addr,
                            *params], capture_output=True, check=True)
            self.assertEqual(prior, self.routes.read_bytes())
            self.assertEqual(prior, (proposal / "routes.previous.json").read_bytes())
            self.assertEqual({name, "routes.previous.json", "routes.next.json"},
                             {p.name for p in proposal.iterdir()})
            pair = proposal / name
            subprocess.run(["bash", Path(__file__).with_name("install-gateway.sh"), "--check",
                            pair / "gateway", addr, mac], capture_output=True, check=True)
            candidate = (proposal / "routes.next.json").read_bytes()
            self.assertEqual(json.loads(prior)["peers"] + [
                {"address": addr, "base_port": 48520, "pair": name}
            ], json.loads(candidate)["peers"])
            shutil.copytree(pair / "client", self.client / name)
            self.routes.write_bytes(candidate)
            report = json.loads(subprocess.check_output([HELPER, "inspect", "--dir", self.client]))
            self.assertEqual(i, report["peers"])
            prior = candidate

    def test_rejects_invalid_oracle_plans_before_writing(self):
        def propose(**options):
            stage(HELPER, self.client, self.out, "100.90.1.1", **options)

        for name in ("", "../client", "oracle-../bad", "oracle-a/b", "oracle-" + "a" * 34):
            with self.subTest(name=name), self.assertRaises(ValueError):
                propose(oracle="100.90.1.2", name=name)
        for opts in ({}, {"syd": "100.90.1.2"}, {"oracle": "100.90.1.1"},
                     {"oracle": "203.0.113.4"}, {"oracle": "100.90.1.2", "mel": "100.90.1.3"}):
            with self.subTest(options=opts), self.assertRaises(ValueError):
                propose(**opts)
        alias = self.root / "alias"
        alias.symlink_to(self.client, target_is_directory=True)
        self.out = alias / "proposal"
        with self.assertRaises(ValueError):
            propose(oracle="100.90.1.2")
        self.assertFalse(self.out.exists())
        self.out = self.root / "proposal"
        (self.client / "oracle-syd").symlink_to(self.root / "missing")
        with self.assertRaises(ValueError):
            propose(oracle="100.90.1.2")
        self.assertFalse(self.out.exists())
        self.assertEqual(self.original, self.routes.read_bytes())

    def test_eight_peer_limit_counts_only_requested_gateways(self):
        peers = [dict(address=f"192.168.10.{i}", base_port=48520) for i in range(1, 8)]
        self.routes.write_text(json.dumps({"peers": peers}))
        with self.assertRaises(ValueError):
            self.prepare()
        stage(HELPER, self.client, self.out, "100.90.1.1", oracle="100.90.1.2", name="oracle-mel")
        candidate = (self.out / "routes.next.json").read_bytes()
        self.assertEqual(8, len(json.loads(candidate)["peers"]))
        self.routes.write_bytes(candidate)
        with self.assertRaises(ValueError):
            stage(HELPER, self.client, self.root / "overflow", "100.90.1.1", oracle="100.90.1.3")
        self.assertFalse((self.root / "overflow").exists())

    def test_keeps_existing_client_and_separates_each_gateway(self):
        original_files = {p.name: p.read_bytes() for p in self.client.iterdir()}
        self.prepare()
        self.assertEqual(original_files, {p.name: p.read_bytes() for p in self.client.iterdir()})
        self.assertEqual(self.original, (self.out / "routes.previous.json").read_bytes())
        self.assertEqual(0, self.out.stat().st_mode & 0o077)
        self.assertEqual(0, (self.out / "routes.next.json").stat().st_mode & 0o077)
        proposed = json.loads((self.out / "routes.next.json").read_bytes())
        self.assertEqual(json.loads(self.original)["peers"], proposed["peers"][:1])
        keys = set()
        check = ["bash", Path(__file__).with_name("install-gateway.sh"), "--check"]
        for city, peer in zip(("syd", "mel"), proposed["peers"][1:]):
            self.assertEqual("vultr-" + city, peer["pair"])
            local = self.out / city / "client"
            remote = self.out / city / "gateway"
            self.assertEqual(12, len(list(remote.iterdir())))
            subprocess.run([*check, remote, peer["address"], "100.90.1.1"],
                           capture_output=True, check=True)
            self.assertNotEqual(0, subprocess.run(
                [*check, local, peer["address"], "100.90.1.1"], capture_output=True).returncode)
            self.assertEqual([dict(address=peer["address"], base_port=48520)],
                             json.loads((local / "routes.json").read_bytes())["peers"])
            for lane in ("browser", "dot", "agent", "services"):
                for a, b in ((local, remote), (remote, local)):
                    self.assertEqual((a / (lane + ".cert")).read_bytes(), (b / (lane + ".peer")).read_bytes())
                    keys.add((a / (lane + ".key")).read_bytes())
            # Simulate the later cutover only in this disposable directory.
            shutil.copytree(local, self.client / peer["pair"])
        self.assertEqual(16, len(keys))
        self.routes.write_bytes((self.out / "routes.next.json").read_bytes())
        report = json.loads(subprocess.check_output([HELPER, "inspect", "--dir", self.client]))
        self.assertEqual(3, report["peers"])
        self.assertEqual(4, len(report["programs"]))
        self.routes.write_bytes(self.original)
        self.assertEqual(1, json.loads(subprocess.check_output([HELPER, "status", "--dir", self.client]))["peers"])

    def test_rejects_wrong_addresses_and_existing_paths(self):
        for addr in ("100.90.1.1", "100.90.1.3", "100.100.100.100", "203.0.113.2", "127.0.0.1", "::1"):
            with self.assertRaises(ValueError):
                self.prepare(syd=addr)
        self.assertFalse(self.out.exists())
        self.out = self.client / "proposal"
        with self.assertRaises(ValueError):
            self.prepare()
        self.out = self.root / "existing"
        self.out.mkdir()
        with self.assertRaises(FileExistsError):
            self.prepare()
        (self.client / "vultr-mel").mkdir()
        with self.assertRaises(ValueError):
            self.prepare()
        self.assertEqual(self.original, self.routes.read_bytes())


if __name__ == "__main__":
    unittest.main()
