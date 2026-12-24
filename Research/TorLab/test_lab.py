"""Exercise safety and teardown without opening sockets or launching Tor."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import lab


def topology():
    nodes = []
    for tag in "aaaarrrch":
        config = dict(backend="TOR", launcher_backend="LOCAL", trusted_networks=[],
                      hs_target_address=lab.LOOPBACK, exit=False, bridge=False, bridgeclient=False,
                      hs_singlehop=False, extra_raw_torrc="", authority=tag == "a", relay=tag in "ar",
                      client=tag == "c", hs=tag == "h")
        nodes.append(dict(_config=config, ip=lab.LOOPBACK, ipv6_addr=None))
    return dict(nodes=nodes, config=dict(testing_tor_network=True))


class TorLabTests(unittest.TestCase):
    def test_upstream_roles(self):
        lab.validate_topology(topology())

    def test_reject_changed_network(self):
        for key, value in (("exit", True), ("launcher_backend", "SSH"), ("hs_singlehop", True),
                           ("client", True), ("hs_target_address", "192.0.2.1"),
                           ("extra_raw_torrc", "ExitRelay 1")):
            network = topology()
            network["nodes"][-1]["_config"][key] = value
            with self.subTest(key=key), self.assertRaises(RuntimeError):
                lab.validate_topology(network)
        network = topology()
        network["config"]["testing_tor_network"] = False
        with self.assertRaises(RuntimeError):
            lab.validate_topology(network)

    @patch.object(lab.sys, "platform", "linux")
    @patch.object(lab.os, "geteuid", return_value=65534)
    def test_requires_loopback_only(self, _uid):
        with patch.object(lab.socket, "if_nameindex", return_value=[(1, "lo"), (2, "eth0")]), \
                patch.object(lab.subprocess, "run") as run, self.assertRaises(RuntimeError):
            lab.run_lab(Path("/unused"), live=True)
        run.assert_not_called()

    def test_runtime_checks_require_distinct_non_exit_nodes(self):
        network = topology()
        with tempfile.TemporaryDirectory() as root, patch.object(lab, "tor_pid") as pid:
            authorities = [f"DirAuthority test{i} 127.0.0.1:{7100+i}" for i in range(4)]
            for i, node in enumerate(network["nodes"]):
                node["dir"] = folder = Path(root) / str(i)
                folder.mkdir()
                lines = ["TestingTorNetwork 1", *authorities]
                if node["_config"]["relay"]:
                    lines.append("ExitRelay 0")
                if node["_config"]["hs"]:
                    lines.append("HiddenServiceVersion 3")
                    (folder / "hidden_service").mkdir()
                    (folder / "hidden_service/hostname").write_text("a" * 56 + ".onion")
                (folder / "torrc").write_text("\n".join(lines))
            pid.return_value = 1
            with self.assertRaisesRegex(RuntimeError, "distinct"):
                lab.check_running(network)
            pid.side_effect = lambda folder: int(folder.name) + 1
            lab.check_running(network)
            relay = network["nodes"][0]["dir"] / "torrc"
            relay.write_text(relay.read_text() + "\nExitRelay 1")
            with self.assertRaisesRegex(RuntimeError, "Non-exit"):
                lab.check_running(network)

    @patch.object(lab, "require_isolation")
    @patch.object(lab, "check_running")
    @patch.object(lab, "files")
    @patch.object(lab.hashlib, "sha256")
    def test_cleanup_even_on_failure(self, sha, _files, _check, _isolate):
        sha.return_value.hexdigest.return_value = lab.TOPOLOGY_SHA256
        for failure in ("bootstrap", "verify"):
            commands = []

            def mock_chutney(argv, **kwargs):
                command = argv[3]
                commands.append(command)
                if command == "init":
                    root = Path(kwargs["env"]["CHUTNEY_DATA_DIR"]) / "nodes"
                    root.mkdir(parents=True)
                    (root / "network.json").write_text(json.dumps(topology()))
                if command == failure:
                    raise subprocess.TimeoutExpired(command, timeout=5)

            with tempfile.TemporaryDirectory() as root, patch.object(lab.subprocess, "run", mock_chutney), \
                    self.assertRaises(subprocess.TimeoutExpired):
                lab.run_lab(Path(root), live=True)
            self.assertEqual(commands[0], "init")
            self.assertEqual(commands[-2:], [failure, "stop"])


if __name__ == "__main__":
    unittest.main()
