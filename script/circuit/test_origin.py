"""Distinguish one page load from idle TCP sockets and extra HTTP requests."""
from http.client import HTTPConnection
import socket
import unittest

from origin import generated_origin


class OriginCounts(unittest.TestCase):
    def test_idle_socket_then_extra_request(self):
        with generated_origin() as server:
            def get(route):
                client = HTTPConnection(*server.server_address, timeout=3)
                try:
                    client.request("GET", route, headers={"Host": server.authority})
                    reply = client.getresponse()
                    reply.read()
                    return reply.status
                finally:
                    client.close()

            with socket.create_connection(server.server_address, timeout=3):
                pass
            self.assertEqual(get("/check"), 200)
            self.assertEqual(server.counts(), (2, 1))
            self.assertTrue(server.single_page_loaded())
            self.assertEqual(get("/unexpected"), 404)
            self.assertFalse(server.single_page_loaded())

    def test_duplicate_page_is_rejected(self):
        with generated_origin() as server:
            for _ in range(2):
                with socket.create_connection(server.server_address, timeout=3) as sock:
                    sock.sendall(f"GET /check HTTP/1.0\r\nHost: {server.authority}\r\n\r\n".encode())
                    while sock.recv(4096):
                        pass
            self.assertEqual(server.counts(), (2, 2))
            self.assertFalse(server.single_page_loaded())
