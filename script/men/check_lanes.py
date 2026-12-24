#!/usr/bin/env python3
"""Verify one staged MEN gateway from an isolated client with no direct fallback."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from ipaddress import IPv4Address
import json
import os
from pathlib import Path
import socket
import stat
import subprocess
import tempfile
import time

LANES = ("browser", "dot", "agent", "services")


def isolate(source, dest, expected):
    info = source.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.getuid():
        raise ValueError("Expected a private, locally owned client folder")
    dest.mkdir(mode=0o700)
    # Exclude all control sockets, other pairings, receipts and tuning history.
    files = [f"{lane}.{ext}" for lane in LANES for ext in ("key", "cert", "peer")]
    for name in ["routes.json", *files]:
        fd = os.open(source / name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as src:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077
                    or info.st_uid != os.getuid() or not 0 < info.st_size <= 8192):
                raise ValueError("Invalid client file or permissions")
            (dest / name).write_bytes(src.read(8193))
    routes = json.loads((dest / "routes.json").read_bytes())
    peers = routes.get("peers", []) if isinstance(routes, dict) else []
    if not isinstance(peers, list) or len(peers) != 1 or not isinstance(peers[0], dict):
        raise ValueError("Expected a single staged peer")
    peer = peers[0]
    if "pair" in peer or "lanes" in peer or (peer.get("direct") and peer.get("address") != expected):
        raise ValueError("Use the new gateway's standalone all-lane client")


def wait_for_ports(proc, state):
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline and proc.poll() is None:
        try:
            data = json.loads(state.read_bytes())
        except (FileNotFoundError, json.JSONDecodeError):
            time.sleep(0.05)
            continue
        ports = [data.get(lane) for lane in LANES]
        if (data.get("pid") != proc.pid or len(set(ports)) != len(LANES)
                or any(type(p) is not int or not 1024 <= p <= 65535 for p in ports)):
            raise ValueError("Unexpected helper state")
        return ports
    raise ValueError("Isolated helper failed to start")


def check(port, expected):
    # A failure to reach a destination (502) is not a local denial (403).
    for target in ("127.0.0.1", "10.0.0.1", "169.254.169.254"):
        with socket.create_connection(("127.0.0.1", port), timeout=4) as conn:
            conn.sendall(f"CONNECT {target}:443 HTTP/1.1\r\nHost: {target}:443\r\n\r\n".encode())
            with conn.makefile("rb") as response:
                if not response.readline(256).startswith(b"HTTP/1.1 403 "):
                    return "FAIL: local destination was not explicitly refused"
    # Ignore curlrc and NO_PROXY. Only this loopback proxy can make the tunnel.
    result = subprocess.run([
        "/usr/bin/curl", "--disable", "--silent", "--max-time", "24", "--max-filesize", "128",
        "--proxy", f"http://127.0.0.1:{port}", "--noproxy", "", "--proto", "=https",
        "--write-out", "\\n%{http_code}", "https://checkip.amazonaws.com/",
    ], capture_output=True, timeout=27, env={"PATH": "/usr/bin:/bin"})
    if result.returncode:
        return f"FAIL: HTTPS request failed (curl exit {result.returncode})"
    body, _, status = result.stdout.rpartition(b"\n")
    if status != b"200" or body.strip() != expected.encode("ascii"):
        return "FAIL: wrong HTTPS response or unexpected egress address"
    return "OK: HTTPS, expected egress, local/private/metadata refused"


def run(helper, client, expected):
    with tempfile.TemporaryDirectory(prefix="men-test-") as tmp:
        isolated, state = Path(tmp) / "client", Path(tmp) / "state"
        isolate(client, isolated, expected)
        with subprocess.Popen([helper.resolve(), "client", "--dir", isolated, "--state", state],
                              stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL) as proc:
            try:
                ports = wait_for_ports(proc, state)
                with ThreadPoolExecutor(max_workers=len(LANES)) as pool:
                    jobs = {lane: pool.submit(check, p, expected) for lane, p in zip(LANES, ports)}
                    ok = True
                    for lane, job in jobs.items():
                        try:
                            message = job.result()
                        except (OSError, subprocess.TimeoutExpired):
                            message = "FAIL: proxy unavailable or timed out"
                        print(f"{lane}: {message}")
                        ok &= message.startswith("OK:")
                return ok and proc.poll() is None
            finally:
                proc.stdin.close()
                try:
                    proc.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    proc.kill()


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--helper", required=True, type=Path)
    parser.add_argument("--client", required=True, type=Path)
    parser.add_argument("--expected-ip", required=True)
    args = parser.parse_args()
    try:
        ip = IPv4Address(args.expected_ip)
        if not ip.is_global or ip.is_multicast:
            raise ValueError("Expected a public IPv4 address")
        raise SystemExit(0 if run(args.helper, args.client, str(ip)) else 1)
    except (OSError, ValueError) as exc:
        parser.exit(1, f"Lane test failed during setup ({type(exc).__name__}).\n")
