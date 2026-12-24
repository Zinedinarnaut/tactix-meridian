# SPDX-FileCopyrightText: Copyright (c) 2026 NVIDIA CORPORATION & AFFILIATES. All rights reserved.
# SPDX-License-Identifier: Apache-2.0
"""Atlas adaptation of NOCA v0.0.1 Lite request and BrowserUseUtil.create_new_tab.

Dot decides the action. The broker already serializes each session on a worker
thread. Use its private Chromium pipe instead of a shared CDP/HTTP listener.
Keep the request ledger only for the lifetime of the disposable desktop.
"""
from contextlib import contextmanager, suppress
from pathlib import Path
import time

from .lite import LiteError, LiteStore, match_route


# Never accept a service, path, CDP method, or target ID from the client.
_TAB = match_route("browser", "POST", "/navigation/create_new_tab")
_RESEARCH = {
    "navigate": match_route("browser", "POST", "/navigation/go_to_url"),
    "read": match_route("browser", "POST", "/state/get_page_content"),
    "scroll": match_route("browser", "POST", "/interaction/scroll"),
    "back": match_route("browser", "POST", "/navigation/go_back"),
    "reload": match_route("browser", "POST", "/navigation/refresh"),
}


class BrowserSession:
    def __init__(self, scratch):
        self.store = LiteStore(Path(scratch) / "noca", busy_timeout=0.1)
        self.session_id = self.store.start(None, force=False)["session_id"]
        self.failed = False

    @contextmanager
    def _request(self, route):
        # NOCA Lite's begin/finish protocol. The local equivalent of a service
        # status describes the command, never the website's HTTP response.
        seq = self.store.begin_request(self.session_id, route.service, route.method, route.path)
        started = time.monotonic()
        try:
            yield
        except Exception as exc:
            self.failed = True
            error = "service_timeout" if isinstance(exc, TimeoutError) else "command_failed"
            with suppress(LiteError):
                self.store.finish_request(seq, duration_ms=round((time.monotonic() - started) * 1000),
                                          error=error)
            raise
        else:
            # An action that reached Chromium must never be repeated on a
            # journal failure. No page content, URLs, or arguments enter SQLite.
            try:
                self.store.finish_request(seq, duration_ms=round((time.monotonic() - started) * 1000),
                                          status_code=200)
            except LiteError:
                self.failed = True

    def research(self, browser, op, request):
        # Other controls (cancel, snapshot, history forward and link-only
        # clicks) have more limited Atlas semantics and stay native.
        route = _RESEARCH.get(op)
        if route is None:
            return browser._snapshot(browser._operate(op, request))
        with self._request(route):
            before = (browser.document, browser.location)
            reading = route.name == "browser.page_content"
            if reading and (not before[0] or browser.loading or browser.pending):
                raise LiteError("page_not_ready")
            frame = browser._snapshot(browser._operate(op, request))
            # A redirect, refresh (even to the same URL), or scriptless
            # meta-refresh can race text extraction. Never attach stale text.
            if reading and (frame.get("loading") or "text" not in frame
                            or before != (browser.document, browser.location)
                            or frame.get("url") != before[1]):
                raise LiteError("page_changed")
            return frame

    def create_new_tab(self, pipe, url):
        """Port of NOCA's tab operation. Verify the target, not a load timer."""
        from engine import public_url
        if not public_url(url):
            raise LiteError("invalid_request")
        with self._request(_TAB):
            initial = _pages(pipe)
            new_target_result = pipe._rpc("Target.createTarget", url=url, background=False)
            new_target_id = new_target_result.get("targetId")
            if not isinstance(new_target_id, str) or not new_target_id or new_target_id in initial:
                raise LiteError("invalid_target")
            # The private desktop already requested foreground creation.
            # Focusing again can steal a user's next action during takeover.
            target = pipe._rpc("Target.getTargetInfo", targetId=new_target_id)["targetInfo"]
            if target.get("type") != "page" or target.get("targetId") != new_target_id:
                raise LiteError("missing_target")
            return new_target_id

    def close(self):
        with suppress(LiteError):
            self.store.terminate("failed" if self.failed else "succeeded")


def _pages(pipe):
    targets = pipe._rpc("Target.getTargets")["targetInfos"]
    return {item["targetId"] for item in targets if item["type"] == "page"}
