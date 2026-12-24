"""A bounded set of temporary Chromium profiles behind the Atlas account service."""
from __future__ import annotations
import asyncio
from collections import deque
import json
import math
import re
import socket
import time
from dataclasses import dataclass, field
from uuid import UUID

import egress
from engine import Browser, public_url

MAX_TABS = 4
IDLE = 10 * 60
MAX_REPLY = 1024 * 1024
DISPLAY_PERIOD = 1 / 60


@dataclass
class Tab:
    engine: object
    lock: asyncio.Lock = field(default_factory=asyncio.Lock)
    touched: float = field(default_factory=time.monotonic)
    desktop: bool = False
    closing: bool = False
    cached: dict | None = None


async def reply(writer, data):
    line = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"
    if len(line) > MAX_REPLY:
        raise ValueError()
    writer.write(line)
    await asyncio.wait_for(writer.drain(), 4)


def desktop():
    from desktop import Desktop
    return Desktop()



async def read_controls(reader, inbox, decoded=None):
    """Bound pressure at the socket. Merge only adjacent compatible motion.

    The queue and last pointer reference belong to this event loop. No await
    occurs between the tail check and replacement. A button, keyboard
    event or ownership change always separates two motion sequences.
    """
    last = None
    try:
        while True:
            line = await reader.readline()
            if not line or len(line) > 8192:
                break
            data = json.loads(line)
            if not isinstance(data, dict) or "op" not in data:
                raise ValueError()
            if decoded is not None and data == {"op": "activity"}:
                # Do not hold decoded-frame credits behind a slow paste or
                # navigation. They never synthesize input or change ownership.
                decoded()
                continue
            point = (type(data.get("x")) is int and 0 <= data["x"] < 1024 and
                     type(data.get("y")) is int and 0 <= data["y"] < 768)
            move = (point and data["op"] == "pointer" and data.get("phase") == "move" and
                    type(data.get("button")) is int and 0 <= data["button"] <= 2)
            scroll = (point and data["op"] == "scroll" and
                      type(data.get("dy")) is int and 0 < abs(data["dy"]) <= 1500)
            if last is not None and not inbox.empty() and data["op"] == last["op"]:
                if move and data["button"] == last["button"]:
                    last["x"], last["y"] = data["x"], data["y"]
                    continue
                if (scroll and (last["x"], last["y"]) == (data["x"], data["y"]) and
                        last["dy"] * data["dy"] > 0 and abs(last["dy"] + data["dy"]) <= 1500):
                    last["dy"] += data["dy"]
                    continue
            await inbox.put(data)
            last = data if move or scroll else None
    except Exception as exc:
        await inbox.put(exc)
    else:
        await inbox.put(None)


class Capture:
    """One encoder per connection and a bounded, measured delivery window."""

    def __init__(self, session, tab, writer):
        self.session, self.tab, self.writer = session, tab, writer
        self.wake = asyncio.Event()
        self.stopping = False
        self.next_frame = 0
        self.earliest_frame = 0
        self.active_until = time.monotonic() + 5
        self.interactive_until = self.preview_until = 0
        self.retry_until = 0
        self.last_change, self.animation_until = -1, 0
        self.feedback = False
        self.pending = deque(maxlen=4)
        self.samples = 0
        self.baseline = float("inf")
        self.delay = self.jitter = self.last_sample = 0
        self.work = 0
        self.revision = 0
        self.last = None

    def decoded(self):
        # Older clients send no activity packets. Keep their stream usable.
        # Acknowledgements are scoped to this connection, grant no control,
        # and deliberately never refresh the desktop's idle timer.
        self.feedback = True
        if self.pending:
            sent, _ = self.pending.popleft()
            sample = time.monotonic() - sent
            # The minimum gradually expires when the path changes. Ignore
            # one unusually fast ACK when estimating typical delivery time.
            self.baseline = min(self.baseline * 1.01 + 0.0005, sample)
            self.delay = sample if not self.samples else 0.75 * self.delay + 0.25 * sample
            if self.samples:
                self.jitter = 0.75 * self.jitter + 0.25 * abs(sample - self.last_sample)
            self.last_sample = sample
            self.samples += 1
        self.wake.set()

    def congested(self):
        return (self.delay > self.baseline + 0.018 or self.jitter > 0.012 or
                sum(size for _, size in self.pending) >= 320 * 1024)

    def work_period(self):
        # Reserve extra capacity when the receiver is falling behind. Work
        # already includes waits for the compositor, CPU and socket drain.
        return max(DISPLAY_PERIOD, self.work / (0.8 if self.congested() else 0.9))

    def window(self):
        # Use only baseline latency to grow the pipeline. Queueing delay
        # should slow the producer, never buy it additional frame credits.
        if self.samples < 4 or self.congested():
            return 2
        return min(4, max(2, math.ceil(self.baseline / self.work_period())))

    def period(self):
        # Credits remain a hard limit even on links slower than 5 FPS.
        delivery = (self.delay + self.jitter) / self.window()
        if self.congested():
            delivery = max(delivery, 1 / 30)
        return min(0.2, max(self.work_period(), delivery))

    def measured(self, elapsed):
        # Capture, encode, JSON serialization and local socket drain. React
        # to sustained load and recover quickly from a scheduling stall.
        if not self.work:
            self.work = elapsed
        else:
            weight = 0.25 if elapsed > self.work else 0.35
            self.work += (elapsed - self.work) * weight

    def changed(self, command, phase=None):
        now = time.monotonic()
        # Request a sample just after Chromium's next paint. A second sample
        # follows quickly in case the compositor missed that first deadline.
        self.next_frame = min(self.next_frame, max(self.earliest_frame, now + (0.012 if self.feedback else 0.018)))
        discrete = command != "scroll" and phase != "move"
        if now >= self.interactive_until or discrete:
            self.retry_until = now + 0.060
        # Do not keep discarding frames when a typist outruns the encoder.
        if discrete and command not in ("key", "text"):
            self.revision += 1
        self.active_until = max(self.active_until, now + (6 if command == "navigate" else 2))
        self.interactive_until = now + 0.32
        if command in ("pointer", "scroll"):
            self.preview_until = now + 0.20
        self.wake.set()

    def changed_pixels(self, now, period):
        # Two changes in succession signal animation even without input.
        # Long-latency paths can legitimately space changes >150ms apart.
        if now - self.last_change < max(0.15, period * 2) and now >= self.interactive_until:
            self.animation_until = now + max(0.32, period * 3)
            self.next_frame = self.earliest_frame
        self.last_change = now
        self.active_until = max(self.active_until, now + 0.24)
        self.next_frame = min(self.next_frame, now + max(period, 0.080))

    async def run(self):
        skipped = False
        while not self.stopping and not self.tab.closing:
            if self.feedback and len(self.pending) >= self.window():
                # Pause *before* sampling Xvfb. Once a credit returns, send
                # the current desktop instead of replaying old screenshots.
                self.wake.clear()
                # A client with a live TCP socket but a broken decoder must
                # not leave this attachment frozen until idle expiry.
                remaining = self.pending[0][0] + 12 - time.monotonic()
                await asyncio.wait_for(self.wake.wait(), max(0, remaining))
                continue
            now = time.monotonic()
            if now < self.next_frame:
                self.wake.clear()
                try:
                    await asyncio.wait_for(self.wake.wait(), self.next_frame - now)
                except asyncio.TimeoutError:
                    pass
                continue
            # Bound work under a high-rate trackpad. An unchanged display
            # skips JPEG encoding and never fills the network queue.
            interactive = self.feedback and now < self.interactive_until
            animation = self.feedback and now < self.animation_until
            period = self.period() if self.feedback else 0.042
            # Keep the display phase across small timer overruns, but never
            # burst to catch up after a slow encode or stalled decoder.
            due = self.next_frame if now - self.next_frame < period / 4 else now
            self.earliest_frame = due + period
            self.next_frame = self.earliest_frame if interactive or animation else now + (
                max(0.080, period) if now < self.active_until else 0.55)
            preview = self.feedback and (now < self.preview_until or animation)
            compact = preview and (self.congested() or self.work > DISPLAY_PERIOD * 0.8)
            revision = self.revision
            frame = await asyncio.to_thread(self.tab.engine.frame, preview=preview, compact=compact)
            if frame.get("jpeg"):
                # A reconnect can race the end of JPEG encoding.
                self.tab.cached = frame
            if self.stopping or self.tab.closing:
                return
            if frame.get("error") or self.tab.engine.closed:
                raise RuntimeError()
            if self.feedback and frame.get("jpeg"):
                self.changed_pixels(now, period)
                # An ACK can shrink the window during capture. Also recheck
                # pixels once when a click or navigation overtakes the encoder,
                # without starving updates during continuous typing or drag.
                if len(self.pending) >= self.window() or (
                        revision != self.revision and not skipped and self.last):
                    skipped = True
                    self.measured(time.monotonic() - now)
                    continue
            if not frame.get("jpeg"):
                if self.feedback and now < self.retry_until and period == DISPLAY_PERIOD:
                    # First sample beat Chromium's paint. Retry within a
                    # display interval without re-encoding unchanged pixels.
                    self.next_frame = min(self.next_frame, max(now + 0.013, time.monotonic() + 0.002))
                if (self.last and not skipped) or not self.tab.cached:
                    continue
                # Reconnect or skipped encode on unchanged pixels. A new
                # sample has now confirmed that the cached JPEG is current.
                frame = self.tab.cached
            skipped = False
            self.last = frame
            self.pending.append((time.monotonic(), len(frame["jpeg"])))
            await reply(self.writer, dict(frame, session=self.session))
            if self.feedback:
                self.measured(time.monotonic() - now)


class Broker:
    def __init__(self, factory=Browser, new_desktop=desktop):
        self.factory = factory
        self.new_desktop = new_desktop
        self.tabs = {}

    async def drop(self, key, tab):
        # The lock on this tab is held while closing its child process group.
        if self.tabs.get(key) is tab:
            del self.tabs[key]
            if tab.engine:
                await asyncio.to_thread(tab.engine.close)

    async def expire(self):
        for key, tab in list(self.tabs.items()):
            if not tab.lock.locked() and time.monotonic() - tab.touched >= IDLE:
                async with tab.lock:
                    await self.drop(key, tab)

    async def run(self, req):
        owner, session, op = req.pop("owner"), str(UUID(req.pop("session"))), req["op"]
        if not re.fullmatch("[0-9a-f]{64}", owner):
            raise ValueError()
        key = owner, session
        await self.expire()
        tab = self.tabs.get(key)
        if tab is None:
            if op == "close":
                return {"session": session}
            if op != "navigate":
                return {"session": session, "error": "expired"}
            if len(self.tabs) >= MAX_TABS:
                return {"session": session, "error": "busy"}
            tab = self.tabs[key] = Tab(self.factory())
        if tab.desktop and op != "close":
            return {"session": session, "error": "blocked"}
        if op == "close" and tab.desktop:
            tab.closing = True
        async with tab.lock:
            if self.tabs.get(key) is not tab:
                return {"session": session, "error": "expired"}
            if op == "close":
                await self.drop(key, tab)
                return {"session": session}
            tab.touched = time.monotonic()
            try:
                result = await asyncio.to_thread(tab.engine.command, req)
            except Exception:
                await self.drop(key, tab)
                return {"session": session, "error": "failed"}
            if tab.engine.closed:
                await self.drop(key, tab)
                return {"session": session, "error": "failed"}
            return {**result, "session": session}

    async def stream(self, req, reader, writer):
        owner, session = req["owner"], str(UUID(req["session"]))
        if not re.fullmatch("[0-9a-f]{64}", owner):
            return
        key = owner, session
        await self.expire()
        tab = self.tabs.get(key)
        if tab is None and len(self.tabs) < MAX_TABS:
            tab = self.tabs[key] = Tab(None, desktop=True)
        if not tab or not tab.desktop or tab.lock.locked() or tab.closing:
            await reply(writer, dict(session=session, error="busy"))
            return
        async with tab.lock:
            try:
                if not tab.engine:
                    tab.engine = await asyncio.to_thread(self.new_desktop)
                await self.pump(session, tab, reader, writer)
            except (ConnectionError, TimeoutError):
                # Leave the profile for a short reconnection window.
                pass
            except Exception:
                tab.closing = True
                await reply(writer, dict(session=session, error="failed"))
            finally:
                if tab.closing or not tab.engine or tab.engine.closed:
                    await self.drop(key, tab)

    async def pump(self, session, tab, reader, writer):
        # One attachment per desktop. The encoder uses its own X display
        # connection. Never close or reattach until that worker has returned.
        manual = False
        inbox = asyncio.Queue(maxsize=64)
        capture = Capture(session, tab, writer)
        incoming = asyncio.create_task(read_controls(reader, inbox, capture.decoded))
        frames = asyncio.create_task(capture.run())
        try:
            while not tab.closing:
                if frames.done():
                    await frames
                    break
                if time.monotonic() - tab.touched >= IDLE:
                    tab.closing = True
                    await reply(writer, dict(session=session, error="expired"))
                    break
                try:
                    data = inbox.get_nowait() if not inbox.empty() else await asyncio.wait_for(inbox.get(), 0.25)
                except asyncio.TimeoutError:
                    continue
                if data is None or tab.closing:
                    break
                if isinstance(data, Exception):
                    raise data
                op = data["op"]
                if op == "close":
                    tab.closing = True
                    await reply(writer, {"session": session})
                    break
                if op in ("takeover", "return"):
                    if manual and op == "return":
                        await asyncio.to_thread(tab.engine.release_buttons)
                    manual = op == "takeover"
                    continue
                if op == "snapshot":
                    if capture.last:
                        await reply(writer, dict(capture.last, session=session))
                    continue
                # Chat can only start navigation. Only the user can send
                # pointer and keyboard events after taking over.
                if not ((op == "navigate" and not manual and public_url(data.get("url"))) or
                        (manual and op in ("pointer", "scroll", "key", "text", "back",
                                           "forward", "reload", "stop"))):
                    await reply(writer, dict(session=session, error="blocked"))
                    continue
                tab.touched = time.monotonic()
                result = await asyncio.to_thread(tab.engine.command, data)
                if result and result.get("error"):
                    problem = "failed" if result["error"] == "failed" else "blocked"
                    await reply(writer, dict(session=session, error=problem))
                else:
                    capture.changed(op, data.get("phase"))
        finally:
            incoming.cancel()
            capture.stopping = True
            capture.wake.set()
            await asyncio.gather(incoming, return_exceptions=True)
            try:
                await frames
            finally:
                if manual and not tab.closing:
                    await asyncio.to_thread(tab.engine.release_buttons)

    async def handle(self, reader, writer):
        try:
            message = await asyncio.wait_for(reader.readline(), 3)
            req = json.loads(message)
            if not isinstance(req, dict):
                return
            if req.get("op") == "stream":
                await self.stream(req, reader, writer)
                return
            result = await self.run(req)
            await reply(writer, result)
        except (OSError, KeyError, AttributeError, ValueError, TypeError, RecursionError):
            pass
        finally:
            writer.close()


async def main():
    # DNS and destination selection belong to the separate egress service.
    # Refuse to run if the private network namespace was not applied.
    if [name for _, name in socket.if_nameindex()] != ["lo"]:
        raise RuntimeError("Browser worker requires a loopback-only namespace")
    broker = Broker()
    proxy = await egress.local_proxy()
    server = await asyncio.start_unix_server(broker.handle, sock=egress.activated(), limit=16384)
    async with server, proxy:
        while True:
            await asyncio.sleep(5)
            await broker.expire()


if __name__ == "__main__":
    asyncio.run(main())
