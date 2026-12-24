"""Exercise the actual isolated Atlas Chromium embedding with local data only."""
import sys

from network import Circuit, ROOT
from origin import generated_origin

sys.path.insert(0, str(ROOT / "script/isolated"))
import circuit_probe


def check():
    with generated_origin() as origin, Circuit(origin.server_port) as circuit:
        with circuit_probe.prepared(circuit.socks_port) as probe:
            probe(origin.server_port, "online")
            baseline = origin.counts()
            # Allow idle speculative sockets only for a successful load. Both
            # outage and bypass checks still require zero new connections.
            if not origin.single_page_loaded() or not all(circuit.running().values()):
                raise RuntimeError("Expected one generated page through the intact circuit")
            print(f"PASS one HTTP request over {baseline[0]} accepted TCP connection(s).", flush=True)
            probe(origin.server_port, "bypass")
            if not origin.stayed_quiet(baseline):
                raise RuntimeError("Chromium connected directly to a loopback origin")
            circuit.pause()
            probe(origin.server_port, "offline")
            if not origin.stayed_quiet(baseline) or circuit.running() != dict(entry=True, middle=False, exit=True, gateway=True):
                raise RuntimeError("Outage reached origin or another worker exited")
            # An IP literal would succeed even with DNS disabled if Chromium
            # chose DIRECT after losing the SOCKS listener.
            circuit.pause("gateway")
            print("Checking a direct loopback navigation with the gateway down.", flush=True)
            probe(origin.server_port, "bypass")
            if not origin.stayed_quiet(baseline) or circuit.running()["gateway"]:
                raise RuntimeError("Chromium fell back to a direct route without the gateway")
            if not origin.single_page_loaded():
                raise RuntimeError("Unexpected HTTP traffic reached the test origin")
            print("PASS Chromium loaded one generated page, no direct or outage connections.")


if __name__ == "__main__":
    check()
