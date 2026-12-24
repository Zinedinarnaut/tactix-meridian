#!/usr/bin/env python3
"""Stage a single relay route from two existing MEN pairings. Never edit live files."""
import argparse
import ipaddress
import json
import os
from pathlib import Path
import re
import stat
import tempfile

from check_lanes import isolate, run
from stage import HELPER, PORT, RELAY_PORT, private_file, public_ip


def private_item(path, kind):
    info = path.lstat()
    if (not kind(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid()
            or (kind is stat.S_ISREG and not 0 < info.st_size <= 8192)):
        raise ValueError("Expected locally owned, private MEN files")


def plan(client, relay, pair):
    address = ipaddress.IPv4Address(relay)
    if not any(address in ipaddress.ip_network(n) for n in
               ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")):
        raise ValueError("Expected the private LAN address of the relay")
    if not re.fullmatch(r"[A-Za-z0-9-]{1,40}", pair):
        raise ValueError("Invalid exit pairing name")
    for folder in (client, client / pair):
        private_item(folder, stat.S_ISDIR)
        private_item(folder / "routes.json", stat.S_ISREG)
    original = (client / "routes.json").read_bytes()
    direct = json.loads((client / pair / "routes.json").read_bytes())
    peers = direct.get("peers") if isinstance(direct, dict) else None
    if not isinstance(peers, list) or len(peers) != 1 or not isinstance(peers[0], dict):
        raise ValueError("Expected a single exit pairing")
    exit_ip = public_ip(peers[0].get("address", ""))
    expected = {"address": exit_ip, "base_port": PORT, "direct": True}
    if direct != {"peers": [expected]} or peers[0].get("direct") is not True:
        raise ValueError("Expected a direct cloud exit")
    entry = {"address": str(address), "base_port": PORT}
    exit_peer = dict(expected, pair=pair)
    # Never silently drop another gateway or an existing lane restriction.
    current = json.loads(original)
    candidate = {"peers": [{"address": str(address), "base_port": RELAY_PORT, "pair": pair}]}
    if current not in ({"peers": [entry, exit_peer]}, {"peers": [exit_peer, entry]}, candidate):
        raise ValueError("Expected exactly the existing entry and exit or their pinned route")
    return original, json.dumps(candidate, separators=(",", ":")).encode(), exit_ip


def verify(helper, client, relay, pair):
    original, proposed, exit_ip = plan(client, relay, pair)
    # Only copy the exit credentials. Even the disposable client cannot
    # negotiate with the old LAN gateway or dial the public address directly.
    with tempfile.TemporaryDirectory(prefix="men-chain-") as tmp:
        folder = Path(tmp) / "client"
        isolate(client / pair, folder, exit_ip)
        peer = json.loads(proposed)["peers"][0]
        del peer["pair"]  # the isolated credential set is at the root
        (folder / "routes.json").write_text(json.dumps({"peers": [peer]}))
        if not run(helper, folder, exit_ip):
            raise ValueError("The relay test failed. No changes made.")
    if plan(client, relay, pair) != (original, proposed, exit_ip):
        raise ValueError("Routes changed during verification")
    return original, proposed


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", type=Path, required=True)
    parser.add_argument("--relay", required=True)
    parser.add_argument("--pair", required=True)
    parser.add_argument("--helper", type=Path, default=HELPER)
    parser.add_argument("--output", type=Path, help="Optional new folder for the tested route proposal")
    args = parser.parse_args()
    try:
        if args.output and args.output.resolve().is_relative_to(args.client.resolve()):
            raise ValueError("Keep the route proposal outside the live client")
        previous, proposed = verify(args.helper, args.client, args.relay, args.pair)
        if args.output:
            args.output.mkdir(mode=0o700)
            private_file(args.output / "routes.previous.json", previous)
            private_file(args.output / "routes.next.json", proposed)
    except (ValueError, OSError, TypeError) as exc:
        parser.exit(1, f"Unable to verify the route. {exc}\n")
