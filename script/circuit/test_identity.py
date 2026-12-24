"""Black-box checks against fresh Atlas workers and a loopback-only origin."""

import os
import select
import socket
import unittest
from contextlib import ExitStack, contextmanager

from network import BINARY, LOOPBACK, RELAYS, TIMEOUT, Worker, receive


class CircuitIdentityTests(unittest.TestCase):
    @contextmanager
    def circuit(self, wrong_server=None, wrong_client=None):
        self.assertTrue(os.path.isabs(BINARY))
        with ExitStack() as stack:
            origin = stack.enter_context(socket.socket(socket.AF_INET, socket.SOCK_STREAM))
            origin.bind((LOOPBACK, 0))
            origin.listen()
            origin.settimeout(TIMEOUT)
            port = origin.getsockname()[1]
            nodes = [Worker(stack, role) for role in RELAYS]
            gateway = Worker(stack, "gateway")
            servers = [node.pins[0] for node in nodes]
            clients = gateway.pins.copy()
            self.assertEqual(len(set(servers + clients)), 6)
            # Substitute a real certificate for the same role from a separate
            # worker, so neither malformed input nor a hostname mismatch suffices.
            with ExitStack() as extras:
                if wrong_server is not None:
                    servers[wrong_server] = Worker(extras, RELAYS[wrong_server]).pins[0]
                    self.assertNotEqual(servers[wrong_server], nodes[wrong_server].pins[0])
                if wrong_client is not None:
                    clients[wrong_client] = Worker(extras, "gateway").pins[wrong_client]
                    self.assertNotEqual(clients[wrong_client], gateway.pins[wrong_client])
            for i in reversed(range(3)):
                nodes[i].route(nodes[i + 1].port if i < 2 else port, clients[i])
            gateway.route(nodes[0].port, port, *servers)
            yield origin, gateway, nodes[2]
            for worker in [*nodes, gateway]:
                self.assertIsNone(worker.child.poll(), f"{worker.role} crashed")

    def request(self, sock, origin, expected):
        sock.sendall(b"\x05\x01\x00")
        self.assertEqual(receive(sock, 2), b"\x05\x00")
        host = b"atlas-circuit.invalid"
        sock.sendall(b"\x05\x01\x00\x03" + bytes([len(host)]) + host
                     + origin.getsockname()[1].to_bytes(2, "big"))
        header = receive(sock, 4)
        self.assertEqual(header[:3], bytes([5, expected, 0]))
        size = receive(sock, 1)[0] if header[3] == 3 else {1: 4, 4: 16}[header[3]]
        receive(sock, size + 2)

    def assert_no_origin(self, origin):
        # Even a connect followed by an immediate close stays in the accept queue.
        self.assertFalse(select.select([origin], [], [], 0.25)[0],
                         "An unauthenticated connection reached the origin")

    def test_authenticated_round_trip(self):
        with self.circuit() as (origin, gateway, _):
            with socket.create_connection((LOOPBACK, gateway.port), TIMEOUT) as client:
                self.request(client, origin, expected=0)
                client.sendall(b"\x00hello\xff")
                with origin.accept()[0] as peer:
                    peer.settimeout(TIMEOUT)
                    self.assertEqual(receive(peer, 7), b"\x00hello\xff")
                    peer.sendall(b"\xffworld\x00")
                    self.assertEqual(receive(client, 7), b"\xffworld\x00")

    def test_wrong_identity_at_each_layer(self):
        for i, role in enumerate(RELAYS):
            for fault in ("wrong_server", "wrong_client"):
                with self.subTest(relay=role, fault=fault):
                    with self.circuit(**{fault: i}) as (origin, gateway, _):
                        with socket.create_connection((LOOPBACK, gateway.port), TIMEOUT) as client:
                            self.request(client, origin, expected=1)
                            self.assert_no_origin(origin)

    def test_direct_plaintext_to_exit(self):
        with self.circuit() as (origin, _, exit_node):
            with socket.create_connection((LOOPBACK, exit_node.port), TIMEOUT) as direct:
                direct.sendall(b"GET / HTTP/1.0\r\n\r\n")
                try:
                    self.assertIn(direct.recv(1), (b"", b"\x15"))  # EOF or TLS alert
                except ConnectionResetError:
                    pass
                self.assert_no_origin(origin)
