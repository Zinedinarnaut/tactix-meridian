"""Exercise the same Lite session and private command path used by Dot."""
from contextlib import closing
import sqlite3
import tempfile
import unittest
from unittest.mock import Mock

import engine
from noca import BrowserSession, LiteError, match_route


class ControllerTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.session = BrowserSession(scratch.name)
        self.addCleanup(self.session.close)
        self.pipe = Mock()
        self.url = "https://example.org/private?q=not-for-the-ledger"
        self.before = {"targetInfos": [{"type": "page", "targetId": "prior", "url": self.url}]}
        self.after = {"targetInfo": {"type": "page", "targetId": "new"}}

    def status(self):
        return self.session.store.status(self.session.session_id, limit=150)

    def test_only_requested_target_and_no_payloads(self):
        self.pipe._rpc.side_effect = [self.before, {"targetId": "new"}, self.after]
        self.assertEqual(self.session.create_new_tab(self.pipe, self.url), "new")
        self.assertEqual([c.args[0] for c in self.pipe._rpc.call_args_list],
                         ["Target.getTargets", "Target.createTarget", "Target.getTargetInfo"])
        self.pipe._rpc.assert_called_with("Target.getTargetInfo", targetId="new")
        row, = self.status()["requests"]
        self.assertEqual((row["path"], row["status_code"]), ("/navigation/create_new_tab", 200))
        with closing(sqlite3.connect(self.session.store.path)) as db:
            self.assertEqual(db.execute("SELECT params, body, artifact FROM requests").fetchall(),
                             [("[]", None, None)])
        self.assertNotIn(b"not-for-the-ledger", self.session.store.path.read_bytes())

    def test_foreign_or_missing_target_and_ambiguous_timeout(self):
        for result in ([{}], [{"targetId": "prior"}], [{"targetId": "new"}, self.before],
                       [{"targetId": "new"}, {"targetInfo": {"type": "page", "targetId": "other"}}],
                       [{"targetId": "new"}, {"targetInfo": {"type": "worker", "targetId": "new"}}],
                       [TimeoutError()], [{"targetId": "new"}, TimeoutError()]):
            self.pipe.reset_mock()
            self.pipe._rpc.side_effect = [self.before, *result]
            with self.assertRaises((LiteError, TimeoutError, KeyError)):
                self.session.create_new_tab(self.pipe, self.url)
            methods = [call.args[0] for call in self.pipe._rpc.call_args_list]
            self.assertEqual(methods.count("Target.createTarget"), 1)
            self.assertNotIn("Target.closeTarget", methods)
        self.assertEqual(self.status()["error_count"], 7)
        self.assertEqual(self.status()["requests"][-1]["error"], "service_timeout")

    def test_no_private_or_arbitrary_tool(self):
        for url in ("file:///etc/passwd", "http://127.0.0.1", "https://localhost/", "chrome://version"):
            with self.assertRaises(LiteError):
                self.session.create_new_tab(self.pipe, url)
        for service, path in (("terminal", "/command/execute"), ("computer", "/actions"),
                              ("browser", "/navigation/close_tab"), ("browser", "/interaction/input_text")):
            with self.assertRaises(LiteError):
                match_route(service, "POST", path)
        self.pipe._rpc.assert_not_called()
        self.assertEqual(self.status()["request_count"], 0)

    def test_profile_isolation_bounded_receipts_and_termination(self):
        with tempfile.TemporaryDirectory() as other:
            different = BrowserSession(other)
            self.assertNotEqual(self.session.session_id, different.session_id)
            different.close()
            with self.assertRaises(LiteError):
                different.create_new_tab(self.pipe, self.url)
        self.pipe._rpc.assert_not_called()
        for _ in range(132):
            self.pipe._rpc.side_effect = [self.before, {"targetId": "new"}, self.after]
            self.session.create_new_tab(self.pipe, self.url)
        self.assertEqual(self.status()["request_count"], 128)
        self.session.close()
        self.assertEqual(self.status()["status"], "succeeded")

    def test_reads_match_loaded_document_even_for_same_url(self):
        browser = engine.Browser()
        browser.noca = self.session
        browser.pid = Mock()
        browser.close = Mock()
        browser.location = self.url
        browser._operate = Mock(return_value="sensitive excerpt")
        def snapshot(text):
            return dict(text=text, url=browser.location, loading=False)
        browser._snapshot = snapshot
        self.assertEqual(browser.command({"op": "read"}), {"error": "blocked"})
        browser._operate.assert_not_called()
        browser.document = "one"
        self.assertEqual(browser.command({"op": "read"})["text"], "sensitive excerpt")
        def refresh(text):
            browser.document = "two"
            return snapshot(text)
        browser._snapshot = refresh
        self.assertEqual(browser.command({"op": "read"}), {"error": "blocked"})
        self.assertEqual(self.status()["error_count"], 2)
        self.assertNotIn(b"sensitive excerpt", self.session.store.path.read_bytes())
        browser.close.assert_not_called()

    def test_fragment_document_matches_history_and_blocks_late_anchor_change(self):
        browser = engine.Browser()
        browser._route(dict(method="Page.frameNavigated", params=dict(frame=dict(
            id="main", loaderId="first", url="https://example.org/", urlFragment="#intro"))))
        self.assertEqual(browser.location, "https://example.org/#intro")
        browser._operate = Mock(return_value="excerpt")
        browser._snapshot = lambda text: dict(text=text, url="https://example.org/#intro", loading=False)
        self.assertEqual(self.session.research(browser, "read", {})["text"], "excerpt")
        browser._route(dict(method="Page.navigatedWithinDocument", params=dict(
            frameId="main", url="https://example.org/#end")))
        with self.assertRaises(LiteError):
            self.session.research(browser, "read", {})


if __name__ == "__main__":
    unittest.main()
