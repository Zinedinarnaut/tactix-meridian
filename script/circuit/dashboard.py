"""Interactive, time-limited TACTIX Meridian Circuit diagnostics on this Mac."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler
import argparse
import json
from pathlib import Path
import secrets
import signal
import subprocess
import threading
import time

from network import Circuit, LOOPBACK, ROOT
from origin import LocalServer, generated_origin

HERE = Path(__file__).resolve().parent
ASSETS = {
    "": ("text/html; charset=utf-8", HERE / "dashboard.html"),
    "dashboard.css": ("text/css; charset=utf-8", HERE / "dashboard.css"),
    "dashboard.js": ("text/javascript; charset=utf-8", HERE / "dashboard.js"),
    "atlas.png": ("image/png", ROOT / "iOS/Resources/Assets.xcassets/AtlasMark.imageset/AtlasMark.png")
}
IDLE_SECONDS = 15 * 60


class Lab:
    def __init__(self, site):
        self.lock = threading.Lock()
        self.site = site
        self.circuit = Circuit(site.server_port)
        self.generation = 1
        self.result = None
        self.last_use = time.monotonic()

    def snapshot(self, action):
        with self.lock:
            if action == "probe":
                expect_block = self.circuit.running() == dict(entry=True, middle=False, exit=True, gateway=True)
                self.result = self.site.check(self.circuit)
                expected = "blocked" if expect_block else "passed"
                if self.result["status"] != expected or not self.circuit.running()["gateway"]:
                    self.result["status"] = "error"
            elif action == "pause":
                self.circuit.pause()
                self.result = None
            elif action == "rebuild":
                replacement = Circuit(self.site.server_port)
                previous, self.circuit = self.circuit, replacement
                previous.close()
                self.generation += 1
                self.result = None
            elif action != "state":
                raise ValueError("Unknown lab action")
            self.last_use = time.monotonic()
            return dict(generation=self.generation, running=self.circuit.running(), result=self.result)

    def close(self):
        with self.lock:
            self.circuit.close()


class Dashboard(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, data=b"", mime="text/plain"):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; style-src 'self'; script-src 'self'; img-src 'self'; "
                         "connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        if data:
            self.wfile.write(data)

    def dispatch(self, post=False):
        server = self.server
        if self.headers.get_all("Host") != [server.authority] or not self.path.startswith(server.prefix):
            return self.send(404)
        item = self.path[len(server.prefix):]
        if post:
            if (self.headers.get_all("Origin") != ["http://" + server.authority] or
                    self.headers.get_all("X-Atlas-Lab") != ["1"] or
                    self.headers.get_all("Content-Length", []) not in ([], ["0"]) or
                    "Transfer-Encoding" in self.headers):
                return self.send(403)
            if item not in {"probe", "pause", "rebuild"}:
                return self.send(404)
        elif item in ASSETS:
            mime, path = ASSETS[item]
            return self.send(200, path.read_bytes(), mime)
        elif item != "state":
            return self.send(404)
        try:
            data = server.lab.snapshot(item)
        except (OSError, RuntimeError, ValueError):
            return self.send(503)
        self.send(200, json.dumps(data).encode("ascii"), "application/json")

    def do_GET(self):
        self.dispatch()

    def do_POST(self):
        self.dispatch(post=True)


@contextmanager
def dashboard():
    with generated_origin() as site:
        lab = Lab(site)
        try:
            with LocalServer((LOOPBACK, 0), Dashboard) as server:
                server.lab = lab
                server.authority = f"{LOOPBACK}:{server.server_port}"
                server.prefix = "/" + secrets.token_urlsafe(24) + "/"
                server.url = "http://" + server.authority + server.prefix
                thread = threading.Thread(target=server.serve_forever, args=(0.1,), daemon=True)
                thread.start()
                try:
                    yield server
                finally:
                    server.shutdown()
                    thread.join()
        finally:
            lab.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--open", action="store_true", help="Open the local diagnostic page in TACTIX Meridian")
    args = parser.parse_args()
    done = threading.Event()
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: done.set())
    with dashboard() as server:
        print("TACTIX Meridian Circuit is testing a local page only. Your browsing is unchanged.", flush=True)
        print(server.url, flush=True)
        print("Press Control-C to stop. The lab closes after 15 minutes of inactivity.", flush=True)
        if args.open:
            app = ROOT / "dist/TACTIX Meridian.app"
            if app.is_dir():
                subprocess.run(["/usr/bin/open", "-a", str(app), server.url], check=True)
            else:
                print("TACTIX Meridian.app was not found. Open the local URL above in a browser.", flush=True)
        while time.monotonic() - server.lab.last_use < IDLE_SECONDS:
            if done.wait(0.5):
                break
    print("TACTIX Meridian Circuit stopped. All four workers have exited.", flush=True)


if __name__ == "__main__":
    main()
