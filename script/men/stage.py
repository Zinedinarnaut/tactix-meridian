#!/usr/bin/env python3
"""Stage one Oracle gateway or a Sydney/Melbourne Vultr pair, entirely offline."""
import argparse
import ipaddress
import json
import os
from pathlib import Path
import re
import stat
import subprocess

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "dist/TACTIX Meridian.app/Contents/Helpers/atlas-men"
PORT = 48520
RELAY_PORT = 48524


def tail_ip(value):
    address = ipaddress.IPv4Address(value)
    if (address not in ipaddress.ip_network("100.64.0.0/10")
            or str(address) == "100.100.100.100"
            or address in ipaddress.ip_network("100.115.92.0/23")):
        raise ValueError("Use the assigned Tailscale IPv4 address of the device")
    return str(address)


def public_ip(value):
    address = ipaddress.IPv4Address(value)
    # Python's is_global includes multicast and varies for special-purpose
    # prefixes across versions. Match the Rust gateway's stricter exclusions.
    special = ("192.0.0.0/24", "192.31.196.0/24", "192.52.193.0/24",
               "192.88.99.0/24", "192.175.48.0/24")
    if (not address.is_global or address.is_multicast
            or any(address in ipaddress.ip_network(prefix) for prefix in special)):
        raise ValueError("Direct MEN requires globally routable unicast IPv4 addresses")
    return str(address)


def private_file(path, contents):
    with os.fdopen(os.open(path, os.O_EXCL | os.O_CREAT | os.O_WRONLY, 0o600), "wb") as stream:
        stream.write(contents)


def stage(helper, client, output, mac, syd=None, mel=None, *, oracle=None, name=None, direct=False):
    if direct and oracle is None:
        raise ValueError("--direct requires --oracle")
    validate = public_ip if direct else tail_ip
    mac = validate(mac)
    # Preserve the original Vultr proposal layout. Oracle can be added one VM
    # at a time, including multiple hosts within a single home region.
    if oracle is not None and syd is None and mel is None:
        if name is None:
            name = "oracle-syd"
        if len(name) > 40 or not re.fullmatch(r"oracle-[a-z0-9]+(?:-[a-z0-9]+)*", name):
            raise ValueError("Use a short Oracle pairing name such as oracle-syd or oracle-syd-2")
        gateways = [(name, name, validate(oracle))]
    elif oracle is None and name is None and syd is not None and mel is not None:
        gateways = [("syd", "vultr-syd", tail_ip(syd)), ("mel", "vultr-mel", tail_ip(mel))]
    else:
        raise ValueError("Provide --oracle with optional --name, or both --syd and --mel")
    addresses = {mac, *(address for _, _, address in gateways)}
    if len(addresses) != len(gateways) + 1:
        raise ValueError("Each device needs a different address")
    source = client / "routes.json"
    info = source.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_size > 8192
            or info.st_uid != os.getuid() or client.is_symlink()):
        raise ValueError("Expected an existing, locally owned MEN route file")
    # Check the actual parent inodes, including aliases on case-insensitive Macs.
    parent = output.parent.resolve(strict=True)
    if any(p.samefile(client) for p in (parent, *parent.parents)):
        raise ValueError("Stage outside your live client folder")
    original = source.read_bytes()
    config = json.loads(original)
    if not isinstance(config, dict) or set(config) != {"peers"}:
        raise ValueError("Unexpected route format")
    peers = config["peers"]
    if not isinstance(peers, list) or not 1 <= len(peers) <= 8 - len(gateways):
        raise ValueError("Need an existing peer and room for the new gateways within the eight-peer limit")
    for peer in peers:
        if not isinstance(peer, dict) or not isinstance(peer.get("address"), str) or "base_port" not in peer:
            raise ValueError("Invalid existing peer")
        if peer["base_port"] == RELAY_PORT and peer.get("pair") and not peer.get("direct"):
            raise ValueError("Cannot add a bypass to a pinned relay route")
        if peer["address"] in addresses:
            raise ValueError("Address already in use by an existing peer")
    for _, name, address in gateways:
        if os.path.lexists(client / name) or any(p.get("pair") == name for p in peers):
            raise ValueError("Pair name already in use")
        peer = {"address": address, "base_port": PORT, "pair": name}
        if direct:
            peer["direct"] = True
        peers.append(peer)
    candidate = json.dumps(config, separators=(",", ":")).encode()
    if len(candidate) > 8192:
        raise ValueError("New route file would exceed the MEN size limit")
    # Use a new private folder every time. A failed run has no routes.next.json.
    output.mkdir(mode=0o700)
    for folder, _, address in gateways:
        pair = output / folder
        pair.mkdir(mode=0o700)
        subprocess.run([helper, "pair-direct" if direct else "pair", "--dir", pair, "--address", address,
                        "--port", str(PORT)], check=True)
    if source.read_bytes() != original:
        raise ValueError("Routes changed while staging. Prepare a fresh plan")
    private_file(output / "routes.previous.json", original)
    private_file(output / "routes.next.json", candidate)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="New directory outside the live profile")
    parser.add_argument("--client", type=Path, required=True, help="Existing client directory (read only)")
    parser.add_argument("--helper", type=Path, default=HELPER)
    parser.add_argument("--direct", action="store_true", help="Use public IPv4 for the Oracle gateway")
    parser.add_argument("--mac", required=True, help="Mac Tailscale IPv4, or home public IPv4 for --direct")
    parser.add_argument("--oracle", help="Oracle VM Tailscale IPv4, or VM public IPv4 for --direct")
    parser.add_argument("--name", help="Oracle pairing label (default oracle-syd)")
    parser.add_argument("--syd", help="Sydney Vultr host's Tailscale IPv4 address")
    parser.add_argument("--mel", help="Melbourne Vultr host's Tailscale IPv4 address")
    args = parser.parse_args()
    try:
        stage(args.helper, args.client, args.output, args.mac, args.syd, args.mel,
              oracle=args.oracle, name=args.name, direct=args.direct)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Staging stopped. {error}\n")
    print("Prepared a route proposal. Only send each gateway/ folder to its own host.")
    print("No servers or active routes were changed.")
