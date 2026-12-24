"""Exercise the local dashboard through HTTP against real relay processes."""
from http.client import HTTPConnection
import json
import unittest
from unittest.mock import patch

from dashboard import ASSETS, dashboard
from network import LOOPBACK, TIMEOUT


class DashboardTests(unittest.TestCase):
    def request(self, server, item, *, method="GET", headers=None, body=None, expected=200):
        conn = HTTPConnection(LOOPBACK, server.server_port, timeout=TIMEOUT)
        try:
            path = item if item.startswith("/") else server.prefix + item
            conn.request(method, path, headers=headers or {}, body=body)
            with conn.getresponse() as reply:
                self.assertEqual(reply.status, expected)
                self.assertEqual(reply.getheader("Cache-Control"), "no-store")
                self.assertIn("frame-ancestors 'none'", reply.getheader("Content-Security-Policy"))
                self.assertIsNone(reply.getheader("Access-Control-Allow-Origin"))
                return reply.read()
        finally:
            conn.close()

    def snapshot(self, server, action):
        headers = {"Origin": "http://" + server.authority, "X-Atlas-Lab": "1"}
        method = "GET" if action == "state" else "POST"
        return json.loads(self.request(server, action, method=method, headers=headers))

    def test_local_controls_and_fresh_identities(self):
        def pins(circuit):
            return {p for worker in circuit.nodes.values() for p in worker.pins}

        with patch("socket.getfqdn", side_effect=AssertionError("unexpected DNS lookup")), dashboard() as server:
            first = server.lab.circuit
            initial = self.snapshot(server, "state")
            self.assertEqual(initial["generation"], 1)
            self.assertTrue(all(initial["running"].values()))
            self.assertIsNone(initial["result"])
            for asset in ASSETS:
                self.assertTrue(self.request(server, asset))
            result = self.snapshot(server, "probe")["result"]
            self.assertEqual((result["status"], result["originHits"]), ("passed", 1))
            stopped = self.snapshot(server, "pause")
            self.assertIsNone(stopped["result"])
            self.assertEqual(stopped["running"], dict(entry=True, middle=False, exit=True, gateway=True))
            result = self.snapshot(server, "probe")["result"]
            self.assertEqual((result["status"], result["originHits"]), ("blocked", 0))
            self.assertEqual(server.lab.site.counts(), (1, 1))
            fresh = self.snapshot(server, "rebuild")
            second = server.lab.circuit
            self.assertEqual(fresh["generation"], 2)
            self.assertIsNone(fresh["result"])
            self.assertTrue(all(fresh["running"].values()))
            self.assertFalse(any(first.running().values()))
            self.assertEqual(len(pins(first) | pins(second)), 12)
            self.assertEqual(self.snapshot(server, "probe")["result"]["status"], "passed")
            self.assertEqual(server.lab.site.counts(), (2, 2))
        self.assertFalse(any(second.running().values()))

    def test_requests_outside_dashboard_cannot_change_state(self):
        with dashboard() as server:
            headers = {"Origin": "http://" + server.authority, "X-Atlas-Lab": "1"}
            self.request(server, "/state", expected=404)
            self.request(server, "pause", expected=404)
            self.request(server, "pause", method="POST", headers=dict(headers, Host="wrong.invalid"), expected=404)
            self.request(server, "/pause", method="POST", headers=headers, expected=404)
            for bad_headers in ({}, {"Origin": headers["Origin"]}, dict(headers, Origin="https://wrong.invalid")):
                self.request(server, "pause", method="POST", headers=bad_headers, expected=403)
            self.request(server, "pause", method="POST", headers=headers, body=b"unexpected", expected=403)
            self.assertTrue(all(self.snapshot(server, "state")["running"].values()))
            self.assertEqual(server.lab.site.counts(), (0, 0))

    def test_unexpected_fault_is_not_a_successful_outage_test(self):
        with dashboard() as server:
            server.lab.circuit.pause("entry")
            result = self.snapshot(server, "probe")["result"]
            self.assertEqual((result["status"], result["originHits"]), ("error", 0))
            self.assertEqual(server.lab.site.counts(), (0, 0))
