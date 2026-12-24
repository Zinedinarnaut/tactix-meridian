"""A unique in-memory loopback origin for the lab. No user URLs or files."""
from contextlib import contextmanager
from http.client import HTTPException, HTTPResponse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from socketserver import TCPServer
import secrets
import threading
import time

from network import LOOPBACK, Rejected, TIMEOUT


class Page(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def parse_request(self):
        # Count every request line, including invalid requests and unexpected
        # methods. Chromium may also open a TCP socket and send no request.
        with self.server.lock:
            self.server.request_lines += 1
            self.server.lock.notify_all()
        return super().parse_request()

    def do_GET(self):
        server = self.server
        if self.path != "/check" or self.headers.get_all("Host") != [server.authority]:
            self.send_error(404)
            return
        with server.lock:
            server.hits += 1
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Security-Policy", "default-src 'none'; img-src data:; frame-ancestors 'none'")
        self.send_header("Content-Length", str(len(server.body)))
        self.end_headers()
        self.wfile.write(server.body)


class LocalServer(ThreadingHTTPServer):
    request_queue_size = 32
    daemon_threads = False
    allow_reuse_address = False

    def server_bind(self):
        if self.server_address[0] != LOOPBACK:
            raise ValueError("The circuit lab must stay on IPv4 loopback")
        # HTTPServer otherwise performs a reverse lookup even for loopback.
        TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address
        self.slots = threading.BoundedSemaphore(self.request_queue_size)

    def process_request(self, request, address):
        request.settimeout(TIMEOUT)
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        super().process_request(request, address)

    def process_request_thread(self, request, address):
        try:
            super().process_request_thread(request, address)
        finally:
            self.slots.release()


class Origin(LocalServer):

    def __init__(self):
        super().__init__((LOOPBACK, 0), Page)
        self.authority = f"atlas-circuit.invalid:{self.server_port}"
        self.body = (b'<!doctype html><meta charset="utf-8"><link rel="icon" href="data:,">'
                     b'<title>Atlas Circuit OK</title><p>Atlas Circuit OK</p>'
                     + secrets.token_hex(24).encode("ascii"))
        self.lock = threading.Condition()
        self.connections = self.hits = self.request_lines = 0

    def get_request(self):
        sock, addr = super().get_request()
        with self.lock:
            self.connections += 1
            self.lock.notify_all()
        return sock, addr

    def counts(self):
        with self.lock:
            return self.connections, self.hits

    def single_page_loaded(self):
        with self.lock:
            return self.connections >= 1 and self.request_lines == self.hits == 1

    def stayed_quiet(self, baseline):
        # Let a connection pending in the accept queue reach the counter.
        with self.lock:
            return not self.lock.wait_for(lambda: self.counts() != baseline, timeout=0.15)

    def check(self, circuit):
        before = self.counts()
        start = time.perf_counter()
        status = "error"
        try:
            with circuit.connection() as sock:
                sock.sendall((f"GET /check HTTP/1.1\r\nHost: {self.authority}\r\n"
                              "Connection: close\r\n\r\n").encode("ascii"))
                with HTTPResponse(sock) as reply:
                    reply.begin()
                    if reply.status == 200 and reply.read(len(self.body) + 1) == self.body:
                        status = "passed"
        except Rejected as failure:
            if failure.code == 1:
                status = "blocked"
        except (OSError, RuntimeError, HTTPException):
            pass
        elapsed = (time.perf_counter() - start) * 1000
        if status == "blocked" and not self.stayed_quiet(before):
            status = "error"
        after = self.counts()
        hits = after[1] - before[1]
        if (status == "passed" and (hits != 1 or after[0] != before[0] + 1)) or (status == "blocked" and after != before):
            status = "error"
        return dict(status=status, elapsedMs=round(elapsed, 2), originHits=hits)


@contextmanager
def generated_origin():
    with Origin() as server:
        thread = threading.Thread(target=server.serve_forever, args=(0.05,), daemon=True)
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join()
