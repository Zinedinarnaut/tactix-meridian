"""Opt-in Tor protocol experiment. No Atlas browser, system proxy or host networking."""
import argparse
from collections import Counter
import hashlib
from importlib.resources import files
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile

FLAVOR = "hs-v3-min"
TOPOLOGY_SHA256 = "7bd5157c5d02bebed27a92184a01388b85e887a8b414a5ee967fce2b30907be1"
LOOPBACK = "127.0.0.1"
SUMMARY = "4 authorities, 3 additional non-exit relays, 1 client and 1 v3 onion service"


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def require_isolation():
    # The runtime command also uses --network=none, no capabilities and no mounts.
    require(sys.platform == "linux" and os.geteuid() == 65534,
            "Run only as the lab container's unprivileged user.")
    require([name for _, name in socket.if_nameindex()] == ["lo"],
            "Refusing to launch with any interface other than loopback.")


def validate_topology(network):
    require(network["config"]["testing_tor_network"] is True, "Test mode required")
    kinds = Counter()
    for node in network["nodes"]:
        cfg = node["_config"]
        require(cfg["backend"] == "TOR" and cfg["launcher_backend"] == "LOCAL",
                "Only local Tor processes allowed")
        require(node["ip"] == LOOPBACK and not node["ipv6_addr"] and not cfg["trusted_networks"]
                and cfg["hs_target_address"] == LOOPBACK, "Loopback addresses required")
        require(not any(cfg[key] for key in ("exit", "bridge", "bridgeclient", "hs_singlehop", "extra_raw_torrc")),
                "Refusing exit, bridge, single-hop or custom settings")
        kinds[tuple(k for k in ("authority", "relay", "client", "hs") if cfg[k])] += 1
    require(kinds == {("authority", "relay"): 4, ("relay",): 3, ("client",): 1, ("hs",): 1},
            "Unexpected Tor roles")


def tor_pid(folder):
    pid = int((folder / "pid").read_text())
    require(Path(f"/proc/{pid}/exe").resolve(strict=True) == Path("/usr/bin/tor").resolve(),
            "Missing live Tor node")
    return pid


def check_running(network):
    pids = set()
    for node in network["nodes"]:
        folder = Path(node["dir"])
        pids.add(tor_pid(folder))
        lines = [line.strip() for line in (folder / "torrc").read_text().splitlines()]
        authorities = [line for line in lines if line.startswith("DirAuthority ")]
        require("TestingTorNetwork 1" in lines and len(set(authorities)) == 4
                and all(f" {LOOPBACK}:" in line for line in authorities),
                "Missing private directory authorities")
        if node["_config"]["relay"]:
            require([s for s in lines if s.startswith("ExitRelay ")] == ["ExitRelay 0"],
                    "Non-exit relay required")
        if node["_config"]["hs"]:
            hostname = (folder / "hidden_service/hostname").read_text().strip()
            require("HiddenServiceVersion 3" in lines and re.fullmatch(r"[a-z2-7]{56}\.onion", hostname),
                    "Missing v3 onion service")
    require(len(pids) == 9, "Expected nine distinct Tor processes")


def run_lab(root, live):
    if live:
        require_isolation()
    topology = files("chutney").joinpath("data/networks/" + FLAVOR)
    require(hashlib.sha256(topology.read_bytes()).hexdigest() == TOPOLOGY_SHA256,
            "Unexpected Chutney network definition. Rebuild the pinned lab image.")
    environment = dict(PATH=os.environ["PATH"], HOME=str(root), PYTHONDONTWRITEBYTECODE="1",
                       CHUTNEY_DATA_DIR=str(root / "net"), CHUTNEY_LISTEN_ADDRESS=LOOPBACK,
                       CHUTNEY_HS_TARGET_ADDRESS=LOOPBACK, CHUTNEY_VERIFY_LISTEN_ADDRESS=LOOPBACK,
                       CHUTNEY_START_TIME="120", CHUTNEY_BOOTSTRAP_TIME="120",
                       CHUTNEY_DATA_BYTES="32768", CHUTNEY_CONNECTIONS="1",
                       CHUTNEY_CONTROLLING_PID=str(os.getpid()))

    def chutney(*args, timeout=30):
        subprocess.run([sys.executable, "-m", "chutney.main", *args], env=environment,
                       cwd=root, timeout=timeout, check=True)

    # init writes metadata. The first live step (bootstrap) generates ephemeral keys.
    chutney("init", "--net=" + FLAVOR)
    network = json.loads((root / "net/nodes/network.json").read_text())
    validate_topology(network)
    print("Validated", SUMMARY)
    if not live:
        print("Configuration only. No Tor processes started.")
        return
    try:
        chutney("bootstrap", timeout=420)
        check_running(network)
        # Chutney's verifier selects onion services and exits. No exits exist here.
        chutney("verify", timeout=150)
        check_running(network)
    finally:
        chutney("stop", timeout=45)
    print("Passed the private onion-service transfer. Chutney stopped the network.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="generate and check Chutney metadata only")
    mode.add_argument("--run", action="store_true", help="run inside the isolated Linux container")
    args = parser.parse_args()
    if not args.run and not args.check:
        print("Dry run.", SUMMARY)
        print("Chutney init → validate → bootstrap → verify onion service → stop.")
        return
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="tl-") as directory:
        run_lab(Path(directory).resolve(), args.run)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ImportError, subprocess.SubprocessError) as err:
        sys.exit(f"Tor lab stopped: {err}")
