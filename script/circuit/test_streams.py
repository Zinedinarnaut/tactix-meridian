"""Controlled local transfers through the Atlas test network."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import os
import socket
import threading
import unittest

from network import Circuit, LOOPBACK, RELAYS, TIMEOUT, receive
from origin import generated_origin


@contextmanager
def origin_socket():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
        server.bind((LOOPBACK, 0))
        server.settimeout(TIMEOUT)
        server.listen()
        yield server


class Link:
    """A one-stream fixture counting only synthetic bytes on a single link."""

    def __init__(self, stack, target, markers, corrupt=False):
        listener = stack.enter_context(origin_socket())
        self.port = listener.getsockname()[1]
        self.tamper = threading.Event()
        self.changed = threading.Event()
        self.found = False
        self.bytes = [0, 0]
        self.corrupt = corrupt

        def pipe(source, sink, index):
            tail = b""
            try:
                while True:
                    data = source.recv(32768)
                    if not data:
                        break
                    if any(marker in tail + data for marker in markers):
                        self.found = True
                    tail = (tail + data)[-128:]
                    self.bytes[index] += len(data)
                    if self.corrupt and index == 0 and self.tamper.is_set() and not self.changed.is_set():
                        # Change one byte in the protected application record
                        # after the test has finished authenticating all hops.
                        data = data[:-1] + bytes([data[-1] ^ 1])
                        self.changed.set()
                    sink.sendall(data)
            except OSError:
                pass
            finally:
                try:
                    sink.shutdown(socket.SHUT_WR)
                except OSError:
                    pass

        def forward():
            with listener.accept()[0] as first, socket.create_connection((LOOPBACK, target), TIMEOUT) as second:
                first.settimeout(TIMEOUT)
                back = threading.Thread(target=pipe, args=(second, first, 1), daemon=True)
                back.start()
                pipe(first, second, 0)
                back.join(TIMEOUT + 1)

        self.thread = threading.Thread(target=forward, daemon=True)
        self.thread.start()
        stack.callback(self.thread.join, TIMEOUT + 1)


class StreamTests(unittest.TestCase):
    def test_no_cleartext_on_three_links(self):
        request = b"atlas-private-request-" + os.urandom(32)
        reply = b"atlas-private-reply-" + os.urandom(32)
        links = {}
        with ExitStack() as stack:
            origin = stack.enter_context(origin_socket())

            def via(role, port):
                links[role] = Link(stack, port, (request, reply))
                return links[role].port

            circuit = stack.enter_context(Circuit(origin.getsockname()[1], via))
            with circuit.connection() as client, origin.accept()[0] as peer:
                peer.settimeout(TIMEOUT)
                client.sendall(request)
                self.assertEqual(receive(peer, len(request)), request)
                peer.sendall(reply)
                self.assertEqual(receive(client, len(reply)), reply)
        self.assertEqual(set(links), set(RELAYS))
        for role, link in links.items():
            self.assertFalse(link.thread.is_alive(), role)
            self.assertGreater(min(link.bytes), max(len(request), len(reply)), role)
            self.assertFalse(link.found, role)

    def test_changed_record_never_reaches_origin(self):
        for role in RELAYS:
            with self.subTest(role=role), ExitStack() as stack:
                origin = stack.enter_context(origin_socket())
                links = {}

                def via(name, port):
                    if name != role:
                        return port
                    links[name] = Link(stack, port, (), corrupt=True)
                    return links[name].port

                circuit = stack.enter_context(Circuit(origin.getsockname()[1], via))
                with circuit.connection() as client, origin.accept()[0] as peer:
                    peer.settimeout(TIMEOUT)
                    link = links[role]
                    link.tamper.set()
                    client.sendall(b"proof")
                    self.assertTrue(link.changed.wait(2))
                    try:
                        self.assertEqual(peer.recv(1), b"")
                    except ConnectionResetError:
                        pass

    def test_stopped_hop_never_falls_back(self):
        with generated_origin() as site:
            for role in RELAYS:
                with self.subTest(role=role), Circuit(site.server_port) as circuit:
                    self.assertEqual(site.check(circuit)["status"], "passed")
                    before = site.counts()
                    circuit.pause(role)
                    self.assertEqual(site.check(circuit)["status"], "blocked")
                    self.assertEqual(site.counts(), before)
                    self.assertFalse(circuit.running()[role])
                self.assertFalse(any(circuit.running().values()))

    def test_live_transfer_stops_with_its_relay(self):
        with origin_socket() as origin, Circuit(origin.getsockname()[1]) as circuit:
            with circuit.connection() as client, origin.accept()[0] as peer:
                peer.settimeout(TIMEOUT)
                client.sendall(b"start")
                self.assertEqual(receive(peer, 5), b"start")
                circuit.pause()
                for stream in (client, peer):
                    try:
                        self.assertEqual(stream.recv(1), b"")
                    except ConnectionResetError:
                        pass

    def test_separate_streams_under_load(self):
        with generated_origin() as site, Circuit(site.server_port) as circuit:
            def run_once(i):
                with circuit.connection() as client:
                    client.sendall(f"GET /check HTTP/1.0\r\nHost: {site.authority}\r\n\r\n".encode("ascii"))
                    response = client.makefile("rb")
                    with response:
                        return response.read(2048).endswith(site.body)
            with ThreadPoolExecutor(max_workers=6) as pool:
                self.assertTrue(all(pool.map(run_once, range(24))))
            self.assertEqual(site.counts(), (24, 24))
