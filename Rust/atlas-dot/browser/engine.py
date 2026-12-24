"""A single, disposable, read-only Chromium page for the Atlas Dot broker.

Chromium speaks NUL-framed JSON on two private pipes. Only the operations
below cross the broker boundary. The system service enforces DNS/IP egress
limits independently, including after redirects and DNS changes.
"""

import fcntl
import json
import os
import re
import select
import signal
import tempfile
import time
from urllib.parse import urljoin, urlsplit

from noca import BrowserSession, LiteError


SHELL = "/usr/lib/chromium/chromium-headless-shell"
WIDTH, HEIGHT = 1024, 768
MAX_MESSAGE = 2 * 1024 * 1024
WALL = 8.1
CSP = (
    "sandbox; default-src 'none'; script-src 'none'; frame-src 'none'; "
    "connect-src 'none'; object-src 'none'; worker-src 'none'; base-uri 'none'; "
    "form-action 'none'; img-src https: data:; style-src https: 'unsafe-inline'; "
    "font-src https: data:; media-src 'none'"
)
DENIED_SUFFIXES = (
    "localhost", "local", "internal", "lan", "localdomain", "home", "home.arpa",
    "test", "invalid", "onion", "arpa", "corp", "intranet", "ts.net", "example"
)
LABEL = re.compile(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?")


def public_url(value):
    """Avoid divergent URL interpretations between urllib and Chromium."""
    if not isinstance(value, str) or not 1 <= len(value) <= 4096:
        return False
    if any(ch.isspace() or ord(ch) < 32 or ch in "\\\x7f" for ch in value):
        return False
    try:
        parsed = urlsplit(value)
        host = parsed.hostname
        if (parsed.scheme != "https" or not host or not parsed.netloc.isascii()
                or "@" in parsed.netloc or "%" in parsed.netloc or parsed.port not in (None, 443)):
            return False
        if parsed.netloc.lower() not in (host, host + ":443"):
            return False
        labels = host.split(".")
        # DNS suffix required by the CONNECT proxy and Rust command contract.
        return (len(value.encode("utf-8")) <= 4096 and len(host) <= 253 and len(labels) > 1
                and all(LABEL.fullmatch(label) for label in labels)
                and (labels[-1].startswith("xn--") or (labels[-1].isalpha() and len(labels[-1]) > 1))
                and not host.endswith(tuple("." + suffix for suffix in DENIED_SUFFIXES)))
    except (UnicodeError, ValueError):
        return False


def clipped(text, limit):
    return text.encode("utf-8", "replace")[:limit].decode("utf-8", "ignore")


class Blocked(Exception):
    """Human-readable command rejection with no untrusted text."""


class EngineError(Exception):
    pass


def high_pipe():
    # Neither original descriptor may alias child fd 3 or 4. Duplicating via
    # posix_spawn avoids preexec_fn / fork callbacks in a threaded broker.
    pair = os.pipe()
    result = []
    try:
        for fd in pair:
            result.append(fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, 5))
        return result
    except Exception:
        for fd in result:
            os.close(fd)
        raise
    finally:
        for fd in pair:
            os.close(fd)


class Browser:
    def __init__(self):
        self.pid = self.profile = self.reader = self.writer = None
        self.closed = False
        self.serial = 0
        self.inbox = bytearray()
        self.pending = None
        self.loading = False
        self.location = ""
        self.failure = None
        self.session = None
        self.frame = None
        self.document = None
        self.noca = None

    def _launch(self):
        self.profile = tempfile.TemporaryDirectory(prefix="atlas-dot-", dir="/tmp", ignore_cleanup_errors=True)
        private = self.profile.name
        self.noca = BrowserSession(private)
        arguments = [
            SHELL, "--remote-debugging-pipe", "--user-data-dir=" + private,
            "--window-size=1024,768", "--force-device-scale-factor=1",
            "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
            "--disable-component-update", "--disable-sync", "--disable-default-apps",
            "--disable-extensions", "--disable-breakpad", "--disable-dev-shm-usage",
            "--disable-quic", "--disable-gpu", "--disable-notifications", "--disable-print-preview",
            "--disable-speech-api", "--disable-webgl", "--disable-remote-fonts",
            "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
            "--disable-features=MediaRouter,Prerender2,SpeculationRulesPrefetch,Translate",
            "--blink-settings=scriptEnabled=false,imagesEnabled=true",
            "--disk-cache-size=10485760", "--proxy-server=http://127.0.0.1:18881",
            "--proxy-bypass-list=<-loopback>",
            "about:blank",
        ]
        child_in, self.writer = high_pipe()
        try:
            self.reader, child_out = high_pipe()
            try:
                actions = [(os.POSIX_SPAWN_OPEN, fd, "/dev/null", os.O_RDWR, 0) for fd in (0, 1, 2)]
                actions += [(os.POSIX_SPAWN_DUP2, child_in, 3), (os.POSIX_SPAWN_DUP2, child_out, 4)]
                env = {"PATH": "/usr/bin:/bin", "HOME": private, "TMPDIR": private, "LANG": "C.UTF-8"}
                self.pid = os.posix_spawn(SHELL, arguments, env, file_actions=actions, setpgroup=0,
                                          setsigdef=(signal.SIGPIPE,))
            finally:
                os.close(child_out)
        finally:
            os.close(child_in)
        os.set_blocking(self.writer, False)
        os.set_blocking(self.reader, False)

        self._rpc("Browser.setDownloadBehavior", behavior="deny")
        self._rpc("Browser.grantPermissions", permissions=[])
        pages = self._rpc("Target.getTargets")["targetInfos"]
        target = next((v["targetId"] for v in pages if v["type"] == "page" and v["url"] == "about:blank"), None)
        if not target:
            target = self._rpc("Target.createTarget", url="about:blank")["targetId"]
        self.session = self._rpc("Target.attachToTarget", targetId=target, flatten=True)["sessionId"]
        self._rpc("Page.enable")
        self.frame = self._rpc("Page.getFrameTree")["frameTree"]["frame"]["id"]
        self._rpc("Emulation.setDeviceMetricsOverride", width=WIDTH, height=HEIGHT, deviceScaleFactor=1, mobile=False)
        self._rpc("Emulation.setScriptExecutionDisabled", value=True)
        self._rpc("Network.setCacheDisabled", cacheDisabled=True)
        self._rpc("Network.setBypassServiceWorker", bypass=True)
        self._rpc("Fetch.enable", patterns=[
            {"urlPattern": "*", "requestStage": "Request"},
            {"urlPattern": "*", "requestStage": "Response", "resourceType": "Document"},
        ], handleAuthRequests=True)

    def close(self):
        if self.closed:
            return
        self.closed = True
        if self.noca:
            self.noca.close()
        for fd in (self.reader, self.writer):
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass
        if self.pid:
            try:
                os.killpg(self.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            end = time.monotonic() + 0.3
            while time.monotonic() < end:
                try:
                    if os.waitpid(self.pid, os.WNOHANG)[0]:
                        break
                except ChildProcessError:
                    break
                time.sleep(0.01)
        if self.profile:
            self.profile.cleanup()

    def _wait(self, fd, flags, until):
        remaining = until - time.monotonic()
        if remaining <= 0:
            return False
        watch = select.poll()
        watch.register(fd, flags)
        return bool(watch.poll(max(1, int(remaining * 1000))))

    def _send(self, method, **params):
        self.serial += 1
        packet = {"id": self.serial, "method": method, "params": params}
        if self.session:
            packet["sessionId"] = self.session
        data = memoryview(json.dumps(packet, separators=(",", ":")).encode() + b"\0")
        while data:
            if not self._wait(self.writer, select.POLLOUT, self.deadline):
                raise TimeoutError
            try:
                data = data[os.write(self.writer, data):]
            except BlockingIOError:
                pass
        return self.serial

    def _next(self, until):
        while time.monotonic() < until:
            boundary = self.inbox.find(0)
            if boundary >= 0:
                packet = json.loads(bytes(self.inbox[:boundary]))
                del self.inbox[:boundary + 1]
                return packet
            if len(self.inbox) > MAX_MESSAGE:
                raise EngineError
            if not self._wait(self.reader, select.POLLIN, until):
                return None
            try:
                chunk = os.read(self.reader, 65536)
            except BlockingIOError:
                continue
            if not chunk:
                raise EngineError
            self.inbox.extend(chunk)
        return None

    def _rpc(self, method, **params):
        serial = self._send(method, **params)
        while True:
            packet = self._next(self.deadline)
            if packet is None:
                raise TimeoutError
            if packet.get("id") == serial:
                if "error" in packet:
                    raise EngineError(method)
                return packet["result"]
            self._route(packet)

    def _route(self, packet):
        if self.pending is not None and packet.get("id") == self.pending:
            self.pending = None
            result = packet.get("result", {})
            if "error" in packet or result.get("errorText") or result.get("isDownload"):
                self.failure = "This page could not be opened in the private browser."
                self.loading = False
            return
        if packet.get("sessionId") != self.session:
            return
        method = packet.get("method")
        event = packet.get("params", {})
        if method == "Fetch.requestPaused":
            self._fetch(event)
        elif method == "Fetch.authRequired":
            self._send("Fetch.continueWithAuth", requestId=event["requestId"],
                       authChallengeResponse={"response": "CancelAuth"})
        elif method == "Page.frameNavigated":
            frame = event["frame"]
            if "parentId" not in frame:
                self.frame = frame["id"]
                self.document = frame.get("loaderId")
                # Chromium reports the hash separately on full navigations.
                # History and same-document navigation include it in the URL.
                self.location = frame["url"] + (frame.get("urlFragment") or "")
                if self.location != "about:blank" and not public_url(self.location):
                    self.failure = "The browser blocked this destination."
                    self._send("Page.stopLoading")
        elif method == "Page.navigatedWithinDocument" and event["frameId"] == self.frame:
            if public_url(event["url"]):
                self.location = event["url"]
        elif method == "Page.frameStoppedLoading" and event["frameId"] == self.frame:
            self.loading = False
        elif method == "Page.frameStartedLoading" and event["frameId"] == self.frame:
            self.loading = True
        elif method in ("Inspector.targetCrashed", "Inspector.detached"):
            raise EngineError

    def _fetch(self, event):
        request = event["request"]
        rid = event["requestId"]
        kind = event["resourceType"]
        document = kind == "Document" and event.get("frameId") == self.frame
        if (request["method"] != "GET" or not public_url(request["url"]) or
                not (document or kind in ("Image", "Stylesheet", "Font"))):
            self._send("Fetch.failRequest", requestId=rid, errorReason="BlockedByClient")
            return
        if "responseErrorReason" in event:
            self._send("Fetch.failRequest", requestId=rid, errorReason="Failed")
            return
        if "responseStatusCode" not in event:
            self._send("Fetch.continueRequest", requestId=rid)
            return
        code = event["responseStatusCode"]
        headers = []
        for entry in event.get("responseHeaders", []):
            name = entry["name"].lower()
            if name in ("refresh", "alt-svc", "link", "set-cookie", "set-cookie2", "report-to", "nel"):
                continue
            if name == "location" and 300 <= code < 400:
                try:
                    valid = public_url(urljoin(request["url"], entry["value"]))
                except ValueError:
                    valid = False
                if not valid:
                    self._send("Fetch.failRequest", requestId=rid, errorReason="BlockedByClient")
                    return
            headers.append(entry)
        headers.append({"name": "Content-Security-Policy", "value": CSP})
        self._send("Fetch.continueResponse", requestId=rid, responseCode=code, responseHeaders=headers)

    def _evaluate(self, expression):
        # Only fixed scripts from this module, in a world separate from page content.
        context = self._rpc("Page.createIsolatedWorld", frameId=self.frame, worldName="Atlas viewer")
        reply = self._rpc("Runtime.evaluate", expression=expression, contextId=context["executionContextId"],
                          returnByValue=True, silent=True, timeout=650)
        if "exceptionDetails" in reply:
            raise Blocked("The page is still loading. Try again shortly.")
        return reply["result"].get("value")

    def _history(self):
        history = self._rpc("Page.getNavigationHistory")
        i = history["currentIndex"]
        entries = history["entries"]
        here = entries[i] if 0 <= i < len(entries) else {}
        previous = next((e for e in reversed(entries[:i]) if public_url(e["url"])), None)
        following = next((e for e in entries[i+1:] if public_url(e["url"])), None)
        return here, previous, following

    @staticmethod
    def _number(req, field, lo, hi):
        n = req.get(field)
        if type(n) is not int or n < lo or n > hi:
            raise Blocked("Invalid browser coordinates.")
        return n

    def _start(self, method, **params):
        if self.loading or self.pending:
            self._rpc("Page.stopLoading")
        self.failure = None
        self.pending = self._send(method, **params)
        self.loading = True

    def _operate(self, op, req):
        if op == "navigate":
            self._start("Page.navigate", url=req["url"])
        elif op in ("back", "forward"):
            _, back, forward = self._history()
            entry = back if op == "back" else forward
            if not entry:
                raise Blocked("No page in this direction.")
            self._start("Page.navigateToHistoryEntry", entryId=entry["id"])
        elif op == "stop":
            self.pending = None
            self._rpc("Page.stopLoading")
            self.loading = False
        elif op != "snapshot":
            if self.pending or not public_url(self.location):
                raise Blocked("Wait for a public page to open first.")
            if op == "reload":
                self._start("Page.reload")
            elif op == "click":
                x = self._number(req, "x", 0, WIDTH - 1)
                y = self._number(req, "y", 0, HEIGHT - 1)
                link = self._evaluate(
                    f"document.elementFromPoint({x},{y})?.closest('a[href]:not([download])')?.href ?? ''"
                )
                if not link:
                    return None
                if not public_url(link):
                    raise Blocked("Only public HTTPS links can be opened.")
                self._start("Page.navigate", url=link)
            elif op == "scroll":
                dy = self._number(req, "dy", -1500, 1500)
                self._evaluate(f"window.scrollBy({{top:{dy},behavior:'instant'}})")
            elif op == "read":
                text = self._evaluate("(document.body?.innerText || '').slice(0,3600)")
                return clipped(text or "", 3600)
        return None

    def _snapshot(self, text):
        # Pump network interceptions while rendering. Slow pages can complete
        # across multiple commands without tying up an account worker.
        until = min(self.deadline - 1.6, time.monotonic() + 1.55)
        while self.loading or self.pending:
            packet = self._next(until)
            if packet is None:
                break
            self._route(packet)
        here, back, forward = self._history()
        if self.failure:
            raise Blocked(self.failure)
        reply = {"loading": bool(self.loading or self.pending),
                 "canGoBack": bool(back), "canGoForward": bool(forward)}
        if self.pending or not public_url(self.location):
            return reply
        current = here.get("url")
        if not public_url(current):
            current = self.location
        reply.update(url=current, title=clipped(here.get("title", ""), 480))
        if text is not None:
            reply["text"] = text
        data = self._rpc("Page.captureScreenshot", format="jpeg", quality=74,
                         fromSurface=True, captureBeyondViewport=False)["data"]
        if len(data) > 940_000:
            raise Blocked("This page is too large to display.")
        reply["jpeg"] = data
        reply["loading"] = bool(self.loading or self.pending)
        return reply

    def command(self, req):
        self.deadline = time.monotonic() + WALL
        if self.closed:
            return {"error": "expired"}
        op = req.get("op") if isinstance(req, dict) else None
        if op not in ("navigate", "back", "forward", "reload", "snapshot", "scroll", "click", "stop", "read"):
            return {"error": "blocked"}
        if op == "navigate" and not public_url(req.get("url")):
            return {"error": "blocked"}
        try:
            if self.pid is None:
                self._launch()
            return self.noca.research(self, op, req)
        except Blocked:
            return {"error": "blocked"}
        except LiteError as error:
            if self.pid is None:
                self.close()
            if error.code in ("page_not_ready", "page_changed"):
                return {"error": "blocked"}
            return {"error": "failed"}
        except (EngineError, OSError, ValueError, KeyError, TypeError, RecursionError):
            self.close()
            return {"error": "failed"}
