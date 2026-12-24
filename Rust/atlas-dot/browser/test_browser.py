import asyncio
import json
import socket
import struct
import sys
import tempfile
import threading
from types import SimpleNamespace
from pathlib import Path
import unittest
from uuid import uuid4
from unittest.mock import Mock, patch

import broker
import engine
import egress
from framebuffer import Framebuffer


class Policy(unittest.TestCase):
    def test_dns_stays_in_connector_without_warning_suppression(self):
        directory = Path(__file__).parent
        for launcher in ("engine.py", "desktop.py"):
            source = (directory / launcher).read_text()
            for forbidden in ("--host-resolver-rules", "--disable-infobars", "--no-sandbox",
                              "--ignore-certificate-errors", "--disable-web-security"):
                self.assertNotIn(forbidden, source)
            self.assertIn("--proxy-server=http://127.0.0.1:18881", source)
            self.assertIn("--proxy-bypass-list=<-loopback>", source)
        service = (directory / "atlas-dot-browser.service").read_text()
        self.assertIn("PrivateNetwork=yes", service)
        self.assertIn("InaccessiblePaths=-/etc/resolv.conf", service)
        policy = json.loads((directory / "managed.json").read_text())
        self.assertEqual(policy["DnsOverHttpsMode"], "off")
        self.assertIs(policy["PasswordManagerEnabled"], False)

    def test_origin(self):
        self.assertTrue(engine.public_url("https://www.example.org/path?q=1"))
        for url in ("https://127.0.0.1", "https://0x7F000001/", "https://0177.1/",
                    "https://[::1]/", "https://user@example.org",
                    "file:///etc/resolv.conf", "http://example.com", "https://localhost.local",
                    "https://this.home.arpa", "https://www.example.org:5555/",
                    "https://example.org\\@localhost", "https://example.org\n/"):
            self.assertFalse(engine.public_url(url))

    def test_egress(self):
        self.assertEqual(egress.parse_target(b"CONNECT Example.org:443 HTTP/1.1\r\n"), "example.org")
        for line in (b"CONNECT host:443 HTTP/1.1\r\n", b"CONNECT example.org:22 HTTP/1.1\r\n",
                     b"GET https://example.org/ HTTP/1.1\r\n", b"CONNECT 127.0.0.1:443 HTTP/1.1\r\n",
                     b"CONNECT my.pi.ts.net:443 HTTP/1.1\r\n", b"CONNECT my.lan:443 HTTP/1.1\r\n",
                     b"CONNECT host.localhost:443 HTTP/1.1\r\n", b"CONNECT u@example.org:443 HTTP/1.1\r\n"):
            with self.assertRaises(ValueError):
                egress.parse_target(line)

    def test_pinning(self):
        self.assertEqual(egress.pin(["1.1.1.1", "1.1.1.1"]), ["1.1.1.1"])
        for ip in ("127.0.0.1", "10.1.2.3", "0.0.0.0", "169.254.169.254", "192.168.0.1",
                   "172.16.1.1", "100.100.100.100", "224.0.0.5", "198.18.0.1", "::ffff:7f00:1"):
            with self.assertRaises(ValueError):
                egress.pin(["1.1.1.1", ip])

    def test_link(self):
        tab = engine.Browser()
        tab.location = "https://example.org/"
        with patch.object(tab, "_evaluate", return_value=""), patch.object(tab, "_start") as mock:
            tab._operate("click", dict(x=0, y=0))
            mock.assert_not_called()
        with patch.object(tab, "_evaluate", return_value="https://localhost/"), self.assertRaises(engine.Blocked):
            tab._operate("click", dict(x=900, y=10))
        with self.assertRaises(engine.Blocked):
            tab._operate("click", dict(x=1024, y=10))
        tab.close()


class Dummy:
    closed = False
    def command(self, request):
        assert not {"owner", "session"}.intersection(request)
        return {"title": "test"}

    def close(self):
        self.closed = True


class Lifecycle(unittest.IsolatedAsyncioTestCase):
    async def test_refuse_worker_without_private_network(self):
        with patch.object(socket, "if_nameindex", return_value=[(1, "lo"), (2, "eth0")]), \
                patch.object(egress, "local_proxy") as proxy:
            with self.assertRaisesRegex(RuntimeError, "loopback"):
                await broker.main()
            proxy.assert_not_called()

    async def test_owner_expiry(self):
        pool = broker.Broker(Dummy)
        body = dict(owner="0" * 64, session=str(uuid4()))
        await pool.run(dict(body, op="navigate"))
        other = await pool.run(dict(body, op="snapshot", owner="1" * 64))
        self.assertEqual(other["error"], "expired")
        tab = next(iter(pool.tabs.values()))
        tab.touched -= 601
        self.assertEqual((await pool.run(dict(body, op="snapshot")))["error"], "expired")
        self.assertTrue(tab.engine.closed)
        self.assertEqual(pool.tabs, {})

    async def test_limit_close(self):
        pool = broker.Broker(Dummy)
        bodies = [dict(owner="0" * 64, session=str(uuid4())) for _ in range(5)]
        for body in bodies[:4]:
            self.assertEqual((await pool.run(dict(body, op="navigate")))["title"], "test")
        self.assertEqual((await pool.run(dict(bodies[-1], op="navigate")))["error"], "busy")
        for body in bodies:
            await asyncio.gather(pool.run(dict(body, op="close")), pool.run(dict(body, op="close")))
        self.assertEqual(pool.tabs, {})


class EncoderTests(unittest.TestCase):
    def test_missing_abi_and_invalid_buffers_use_fallback(self):
        import fastjpeg
        with patch.object(fastjpeg, "_lib", None):
            self.assertIsNone(fastjpeg.encode(bytes(Framebuffer.SIZE), False))
        with patch.object(fastjpeg, "_lib") as lib:
            for frame in (None, b"", bytes(16), bytearray(Framebuffer.SIZE), bytes(Framebuffer.SIZE+1)):
                self.assertIsNone(fastjpeg.encode(frame, False))
            lib.tjInitCompress.assert_not_called()

    def test_native_bgrx_quality_and_bounds(self):
        import fastjpeg
        if fastjpeg._lib is None:
            self.skipTest("libturbojpeg is optional")
        import io
        from PIL import Image
        raw = bytes((25, 50, 211, 0)) * (engine.WIDTH * engine.HEIGHT)
        for preview in (True, False):
            encoded = fastjpeg.encode(raw, preview)
            self.assertIsNotNone(encoded)
            self.assertLessEqual(len(encoded), 740000)
            with Image.open(io.BytesIO(encoded)) as image:
                self.assertEqual(image.size, (engine.WIDTH, engine.HEIGHT))
                self.assertTrue(all(abs(a-b) <= 3 for a,b in zip(image.getpixel((5, 5)), (211, 50, 25))))


class PrivateFramebuffer(unittest.TestCase):
    @staticmethod
    def xwd():
        header = [160, 7, 2, 24, 1024, 768, 0, 0, 32, 0, 32, 32, 4096, 4,
                  0xff0000, 0xff00, 0xff, 8, 256, 256, 1024, 768, 0, 0, 0]
        return struct.pack(">25I", *header) + bytes(60 + 256 * 12)

    def test_private_snapshot_retains_only_the_original_inode(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "Xvfb_screen0"
            pixels = bytes([14, 191, 24, 0]) * (1024 * 768)
            path.write_bytes(self.xwd() + pixels)
            display = Framebuffer(Path(folder))
            try:
                self.assertFalse(path.exists())
                path.write_bytes(b"replacement")
                self.assertEqual(display.pixels(), pixels)
            finally:
                display.close()
                display.close()

    def test_truncated_invalid_geometry_and_links_are_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "Xvfb_screen0"
            for raw in (b"", self.xwd(), bytes(100 + Framebuffer.SIZE)):
                path.write_bytes(raw)
                with self.assertRaises(ValueError):
                    Framebuffer(Path(folder))
            target = Path(folder) / "unrelated"
            target.write_bytes(b"untouched")
            path.symlink_to(target)
            with self.assertRaises(OSError):
                Framebuffer(Path(folder))
            self.assertEqual(target.read_bytes(), b"untouched")


class DesktopInput(unittest.TestCase):
    def setUp(self):
        # Run the actual command handler on hosts without an X server. The
        # fixture models a shifted colon and two different keymap groups.
        self.events = []
        xk = SimpleNamespace(XK_Shift_L=50, string_to_keysym={"Return": 36}.__getitem__)
        xtest = SimpleNamespace(fake_input=lambda display, op, code: self.events.append((op, code)))
        x = SimpleNamespace(KeyPress="down", KeyRelease="up")
        with patch.dict(sys.modules, {
            "PIL": SimpleNamespace(Image=None),
            "Xlib": SimpleNamespace(X=x, XK=xk, Xatom=None, display=None, error=None),
            "Xlib.ext": SimpleNamespace(xtest=xtest),
            "Xlib.protocol": SimpleNamespace(event=None),
        }):
            sys.modules.pop("desktop", None)
            from desktop import Desktop
        self.desktop = Desktop.__new__(Desktop)
        self.desktop.closed = False
        self.desktop.screen = Mock()
        self.desktop.screen.keysym_to_keycode.side_effect = lambda code: code
        self.desktop.screen.keysym_to_keycodes.side_effect = lambda code: [
            (0, 2), (47, 1) if code == ord(":") else (code, 0)]

    def test_grouped_address_text_precedes_immediate_enter(self):
        address = "https://example.com/"
        self.assertEqual(self.desktop.command(dict(op="text", text=address)), {})
        self.assertEqual(self.desktop.command(dict(op="key", key="Return")), {})
        codes = []
        for char in address:
            if char == ":":
                codes.extend([("down", 50), ("down", 47), ("up", 47), ("up", 50)])
            else:
                codes.extend([("down", ord(char)), ("up", ord(char))])
        self.assertEqual(self.events, codes + [("down", 36), ("up", 36)])

    def test_unmapped_suffix_never_emits_partial_keystrokes(self):
        self.desktop.screen.keysym_to_keycodes.side_effect = [[(38, 0)], []]
        self.desktop.atom = {}  # force the fallback to reject the paste
        self.assertEqual(self.desktop.command(dict(op="text", text="a?")), {"error": "blocked"})
        self.assertEqual(self.events, [])

    def test_motion_preview_refines_once_even_without_another_pixel_change(self):
        screen = self.desktop
        screen.server = Mock()
        screen.server.poll.return_value = None
        screen.pipe = Mock()
        screen.framebuffer = Mock()
        screen.framebuffer.pixels.return_value = b"first"
        screen.previous, screen.preview, screen.last_title = None, False, ""
        screen.atom = {"_NET_WM_NAME": 1, "UTF8_STRING": 2}
        screen.next_title = 0
        screen.window = Mock()
        screen.window.get_property.return_value = None
        image, selector = Mock(), Mock(POLLHUP=1, POLLERR=2)
        selector.poll.return_value.poll.return_value = []
        qualities = []

        def encode(output, format, quality, subsampling):
            qualities.append((quality, subsampling))
            output.write(bytes([quality]))

        image.frombytes.return_value.save.side_effect = encode
        with patch.dict(screen.frame.__globals__, Image=image, select=selector):
            first = screen.frame()
            self.assertFalse(screen.frame(preview=True))  # static text stays sharp
            screen.framebuffer.pixels.return_value = b"scrolled"
            motion = screen.frame(preview=True)
            self.assertFalse(screen.frame(preview=True))
            self.assertNotEqual(first["jpeg"], motion["jpeg"])
            screen.framebuffer.pixels.return_value = b"busy"
            self.assertNotEqual(screen.frame(preview=True, compact=True)["jpeg"], motion["jpeg"])
            self.assertEqual(screen.frame()["jpeg"], first["jpeg"])
            self.assertFalse(screen.frame())
        self.assertEqual(qualities, [(78, 1), (60, 2), (46, 2), (78, 1)])


class FakeDesktop:
    """One initial frame, then unchanged pixels just like an idle desktop."""
    def __init__(self):
        self.image = uuid4().hex
        self.sent = self.closed = False
        self.commands = []
        self.closes = 0
        self.releases = 0

    def release_buttons(self):
        self.releases += 1

    def frame(self, preview=False, compact=False):
        if self.sent:
            return {}
        self.sent = True
        return {"jpeg": self.image, "title": "New Tab"}

    def command(self, data):
        self.commands.append(data)
        return {}

    def close(self):
        self.closed = True
        self.closes += 1


class DesktopStream(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.pool = broker.Broker(Dummy, FakeDesktop)
        self.session = str(uuid4())
        self.owner = "a" * 64
        self.clients = []

    async def asyncTearDown(self):
        for _, writer, task in self.clients:
            writer.close()
            await writer.wait_closed()
            await asyncio.wait_for(task, 2)
        for key, tab in list(self.pool.tabs.items()):
            await self.pool.drop(key, tab)

    async def connect(self, op="stream", owner=None):
        # Exercise the same line framing, EOF handling and locks as a real
        # broker connection, without a service, filesystem socket or X server.
        a, b = socket.socketpair()
        reader, writer = await asyncio.open_unix_connection(sock=a)
        server = await asyncio.open_unix_connection(sock=b)
        client = reader, writer, asyncio.create_task(self.pool.handle(*server))
        self.clients.append(client)
        await self.send(client, op, session=self.session, owner=owner or self.owner)
        return client

    async def send(self, client, op, **params):
        client[1].write(json.dumps({"op": op, **params}).encode() + b"\n")
        await client[1].drain()

    async def receive(self, client):
        packet = json.loads(await asyncio.wait_for(client[0].readline(), 2))
        self.assertEqual(packet.pop("session"), self.session)
        return packet

    async def test_motion_coalesces_without_reordering_keyboard_and_button_events(self):
        reader = asyncio.StreamReader()
        inbox = asyncio.Queue(maxsize=64)
        move = lambda x: dict(op="pointer", x=x, y=243, phase="move", button=0)
        down = dict(op="pointer", x=96, y=243, phase="down", button=0)
        key = dict(op="key", key="l", modifiers=8)
        events = [move(n) for n in range(96)] + [down, move(97), move(103), key, move(104)]
        for event in events:
            reader.feed_data(json.dumps(event).encode() + b"\n")
        reader.feed_eof()
        await asyncio.wait_for(broker.read_controls(reader, inbox), 2)
        actual = []
        while not inbox.empty():
            actual.append(inbox.get_nowait())
        self.assertEqual(actual, [move(95), down, move(103), key, move(104), None])

    async def test_credits_do_not_queue_behind_input_and_only_compatible_scroll_is_merged(self):
        reader, inbox = asyncio.StreamReader(), asyncio.Queue()
        credit = Mock()
        wheel = lambda x, dy: dict(op="scroll", x=x, y=100, dy=dy)
        events = [wheel(10, 96), {"op": "activity"}, wheel(10, 96), wheel(10, -96),
                  wheel(11, -96), {"op": "return"}, wheel(11, -96), wheel(11, -1500)]
        for event in events:
            reader.feed_data(json.dumps(event).encode() + b"\n")
        reader.feed_eof()
        await broker.read_controls(reader, inbox, credit)
        credit.assert_called_once_with()
        self.assertEqual([inbox.get_nowait() for _ in range(inbox.qsize())],
                         [wheel(10, 192), *events[3:], None])

    async def test_high_latency_window_is_bounded_and_contracts_on_congestion(self):
        capture = broker.Capture(self.session, None, None)
        self.assertEqual(capture.window(), 2)
        with patch.object(broker.time, "monotonic", return_value=1.0):
            for _ in range(4):
                capture.pending.append((0.88, 12000))
                capture.decoded()
            self.assertEqual(capture.window(), 4)
            capture.pending.append((0.88, 350000))
            self.assertEqual(capture.window(), 2)
            capture.decoded()
            capture.pending.append((0.48, 12000))
            capture.decoded()
            self.assertEqual(capture.window(), 2)

    async def test_missed_paint_uses_one_short_retry_without_sending_duplicates(self):
        tab = broker.Tab(FakeDesktop())
        capture = broker.Capture(self.session, tab, None)
        capture.feedback = True
        capture.changed("key")
        capture.last = {"jpeg": "prior"}
        tab.engine.sent = True
        async def wait_for_retry(coro, delay):
            coro.close()
            self.assertLessEqual(delay, 0.014)
            capture.stopping = True
        with patch.object(broker.asyncio, "wait_for", side_effect=wait_for_retry) as waiter:
            await capture.run()
        waiter.assert_called_once()
        self.assertFalse(capture.pending)

    async def test_capture_does_not_block_input_and_cleanup_waits_for_inflight_capture(self):
        client = await self.connect()
        await self.receive(client)
        desktop = self.pool.tabs[self.owner, self.session].engine
        waiting, released, typed = threading.Event(), threading.Event(), threading.Event()
        def capture(preview=False, compact=False):
            waiting.set()
            released.wait(2)
            return {}
        def command(data):
            if data["op"] == "key":
                typed.set()
        desktop.frame, desktop.command = capture, command
        try:
            self.assertTrue(await asyncio.to_thread(waiting.wait, 1))
            await self.send(client, "takeover")
            await self.send(client, "key", key="Tab", modifiers=2)
            self.assertTrue(await asyncio.to_thread(typed.wait, 1))
            await self.send(client, "close")
            self.assertEqual(await self.receive(client), {})
            self.assertFalse(desktop.closed)
        finally:
            released.set()
        await asyncio.wait_for(client[2], 2)
        self.assertTrue(desktop.closed)

    async def test_slow_decoder_pauses_sampling_not_controls_then_skips_stale_frames(self):
        client = await self.connect()
        await self.receive(client)
        tab = self.pool.tabs[self.owner, self.session]
        touched = tab.touched
        await self.send(client, "activity")
        await self.send(client, "snapshot")
        await self.receive(client)
        self.assertEqual(tab.touched, touched)
        samples = []

        def sample(preview=False, compact=False):
            samples.append(preview)
            return {"jpeg": str(len(tab.engine.commands))}

        tab.engine.frame = sample
        await self.send(client, "takeover")
        await self.send(client, "scroll", dy=90, x=50, y=50)
        await self.receive(client)
        await self.receive(client)
        await self.send(client, "key", key="Home")
        await self.send(client, "key", key="Tab")
        await asyncio.sleep(0.16)
        self.assertEqual(len(samples), 2)
        self.assertIn(True, samples)
        self.assertEqual([op["op"] for op in tab.engine.commands], ["scroll", "key", "key"])
        await self.send(client, "activity")
        self.assertEqual((await self.receive(client))["jpeg"], "3")
        await self.send(client, "close")
        self.assertEqual(await self.receive(client), {})
        await asyncio.wait_for(client[2], 2)

    async def test_unfinished_drag_releases_on_handoff_and_eof(self):
        client = await self.connect()
        await self.receive(client)
        desktop = self.pool.tabs[self.owner, self.session].engine
        await self.send(client, "takeover")
        await self.send(client, "pointer", phase="down", button=0, x=210, y=420)
        await self.send(client, "return")
        await self.send(client, "snapshot")
        await self.receive(client)
        self.assertEqual(desktop.releases, 1)
        await self.send(client, "takeover")
        await self.send(client, "pointer", phase="down", button=2, x=25, y=32)
        client[1].close()
        await asyncio.wait_for(client[2], 2)
        self.assertEqual(desktop.releases, 2)

    async def test_uncertain_navigation_is_not_replayed_and_keeps_session(self):
        client = await self.connect()
        initial = await self.receive(client)
        desktop = self.pool.tabs[self.owner, self.session].engine
        desktop.command = Mock(return_value={"error": "failed", "url": "secret"})
        await self.send(client, "navigate", url="https://example.org/")
        self.assertEqual(await self.receive(client), {"error": "failed"})
        await self.send(client, "takeover")
        await self.send(client, "snapshot")
        self.assertEqual(await self.receive(client), initial)
        desktop.command.assert_called_once()
        self.assertFalse(desktop.closed)

    async def test_takeover_separates_chat_navigation_and_user_input(self):
        client = await self.connect()
        initial = await self.receive(client)
        desktop = self.pool.tabs[self.owner, self.session].engine
        self.assertEqual(initial["jpeg"], desktop.image)
        for op, params in [("text", {"text": "before"}), ("pointer", {"x": 12, "y": 4}),
                           ("navigate", {"url": "https://localhost/"})]:
            await self.send(client, op, **params)
            self.assertEqual(await self.receive(client), {"error": "blocked"})
        page = {"op": "navigate", "url": "https://example.org/"}
        await self.send(client, **page)
        await self.send(client, "takeover")
        await self.send(client, **page)
        self.assertEqual(await self.receive(client), {"error": "blocked"})
        inputs = [dict(op="pointer", x=42, y=87, phase="down", button=0),
                  dict(op="pointer", x=42, y=87, phase="up", button=0),
                  dict(op="key", key="l", modifiers=8), dict(op="text", text="München"),
                  dict(op="scroll", x=400, y=250, dy=200)]
        for command in inputs:
            await self.send(client, **command)
        await self.send(client, "return")
        await self.send(client, "key", key="Return")
        self.assertEqual(await self.receive(client), {"error": "blocked"})
        await self.send(client, **page)
        await self.send(client, "snapshot")
        self.assertEqual(await self.receive(client), initial)
        self.assertEqual(desktop.commands, [page, *inputs, page])

    async def test_duplicate_attachment_and_other_owner_cannot_control_tab(self):
        client = await self.connect()
        first = await self.receive(client)
        self.assertEqual(await self.receive(await self.connect()), {"error": "busy"})
        self.assertEqual(await self.receive(await self.connect("snapshot")), {"error": "blocked"})
        other = await self.connect(owner="b" * 64)
        self.assertNotEqual((await self.receive(other))["jpeg"], first["jpeg"])
        await self.send(other, "takeover")
        await self.send(other, "key", key="Tab")
        await self.send(other, "close")
        self.assertEqual(await self.receive(other), {})
        await asyncio.wait_for(other[2], 2)
        self.assertEqual(list(self.pool.tabs), [(self.owner, self.session)])
        await self.send(client, "snapshot")
        self.assertEqual(await self.receive(client), first)
        self.assertEqual(self.pool.tabs[self.owner, self.session].engine.commands, [])

    async def test_reconnect_restores_frame_without_retaining_control_and_close_disposes_once(self):
        client = await self.connect()
        first = await self.receive(client)
        desktop = self.pool.tabs[self.owner, self.session].engine
        await self.send(client, "takeover")
        await self.send(client, "key", key="Tab")
        client[1].close()
        await asyncio.wait_for(client[2], 2)
        self.assertEqual(desktop.commands, [{"op": "key", "key": "Tab"}])
        self.assertFalse(desktop.closed)
        resumed = await self.connect()
        self.assertEqual(await self.receive(resumed), first)
        await self.send(resumed, "key", key="Return")
        self.assertEqual(await self.receive(resumed), {"error": "blocked"})
        self.assertEqual(len(desktop.commands), 1)
        await self.send(resumed, "close")
        self.assertEqual(await self.receive(resumed), {})
        await asyncio.wait_for(resumed[2], 2)
        self.assertEqual(await self.receive(await self.connect("close")), {})
        self.assertEqual(desktop.closes, 1)
        self.assertEqual(self.pool.tabs, {})


if __name__ == "__main__":
    unittest.main()
