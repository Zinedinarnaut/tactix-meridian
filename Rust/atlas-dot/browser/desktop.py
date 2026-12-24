"""One disposable Chromium desktop per Atlas Dot session, with no TCP display."""
import base64
import io
import os
import secrets
import select
import signal
import socket
import struct
import subprocess
import tempfile
import threading
import time
from pathlib import Path

from PIL import Image
from Xlib import X, XK, Xatom, display, error
from Xlib.ext import xtest
from Xlib.protocol import event

from engine import Browser, EngineError, WIDTH, HEIGHT, clipped, high_pipe, public_url
from noca import BrowserSession, LiteError
from framebuffer import Framebuffer
import fastjpeg

CHROME = "/usr/lib/chromium/chromium"
_AUTH_LOCK = threading.Lock()
_KEYS = frozenset("""
    BackSpace Tab Return Escape Delete Insert Home End Left Up Right Down
    Page_Up Page_Down Prior Next space minus equal comma period slash grave
    backslash bracketleft bracketright semicolon apostrophe plus
    F1 F2 F3 F4 F5 F6 F7 F8 F9 F10 F11
""".split())


def _auth_record(number, cookie):
    def pack(value):
        return struct.pack(">H", len(value)) + value
    return (struct.pack(">H", 256) + pack(socket.gethostname().encode()) +
            pack(number) + pack(b"MIT-MAGIC-COOKIE-1") + pack(cookie))


def _connect(number, authority):
    # python-xlib reads one process-wide variable at connect time. Only hold
    # the lock around that call. All child processes have explicit environments.
    with _AUTH_LOCK:
        old = os.environ.get("XAUTHORITY")
        try:
            os.environ["XAUTHORITY"] = authority
            return display.Display("unix/:" + number)
        finally:
            if old is None:
                os.environ.pop("XAUTHORITY", None)
            else:
                os.environ["XAUTHORITY"] = old


class Desktop:
    def __init__(self):
        self.closed = False
        self.screen = self.capture = self.server = self.window = self.profile = None
        self.pipe = Browser()  # Transport only. No headless page or read API.
        self.noca = None
        self.framebuffer = None
        self.held_buttons = set()
        self.previous = None
        self.preview = False
        self.last_title = ""
        self.next_title = 0
        try:
            self.profile = tempfile.TemporaryDirectory(prefix="dot-screen-", dir="/tmp", ignore_cleanup_errors=True)
            home = self.profile.name
            self.env = {
                "PATH": "/usr/bin:/bin", "HOME": home, "TMPDIR": home, "LANG": "C.UTF-8",
                "XDG_RUNTIME_DIR": home, "XDG_CONFIG_HOME": home + "/config",
                "XDG_CACHE_HOME": home + "/cache", "XAUTHORITY": home + "/Xauthority",
                "GSETTINGS_BACKEND": "memory", "NO_AT_BRIDGE": "1",
            }
            self._display()
            self._launch()
            self.noca = BrowserSession(home)
        except Exception:
            self.close()
            raise

    def _display(self):
        cookie = secrets.token_bytes(16)
        authority = Path(self.env["XAUTHORITY"])
        authority.write_bytes(_auth_record(b"", cookie))
        authority.chmod(0o600)
        frames = Path(self.profile.name, "display")
        frames.mkdir(mode=0o700)
        read, write = os.pipe()
        try:
            # Xvfb owns allocation/locking, even across simultaneous launches.
            self.server = subprocess.Popen(
                ["/usr/bin/Xvfb", "-displayfd", str(write), "-screen", "0", "1024x768x24",
                 "-fbdir", str(frames), "-nolisten", "tcp", "-noreset", "-auth", str(authority), "-extension", "MIT-SHM"],
                env=self.env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                pass_fds=(write,), start_new_session=True)
            if not select.select([read], [], [], 3)[0]:
                raise TimeoutError("Display startup")
            number = os.read(read, 32).strip()
        finally:
            os.close(read)
            os.close(write)
        if not number.isdigit() or self.server.poll() is not None:
            raise RuntimeError("Display unavailable")
        authority.write_bytes(_auth_record(number, cookie))
        self.env["DISPLAY"] = ":" + number.decode()
        self.screen = _connect(number.decode(), str(authority))
        if not self.screen.has_extension("XTEST"):
            raise RuntimeError("Missing XTEST")
        # A private, independently authenticated X11 connection per direction.
        # No input or clipboard request queues behind a 3 MiB GetImage reply.
        self.capture = _connect(number.decode(), str(authority))
        self.capture_root = self.capture.screen().root
        try:
            self.framebuffer = Framebuffer(frames)
        except (ValueError, OSError):
            # Different XWD layout. Use normal X11 capture with the same
            # display cookie and bounded lifetime as this desktop.
            (frames / "Xvfb_screen0").unlink(missing_ok=True)
        self.root = self.screen.screen().root
        self.owner = self.root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
        self.atom = {name: self.screen.intern_atom(name) for name in
                     ("CLIPBOARD", "TARGETS", "TEXT", "UTF8_STRING", "_NET_WM_NAME")}

    def _launch(self):
        args = [
            CHROME, "--user-data-dir=" + self.profile.name + "/profile", "--ozone-platform=x11",
            "--remote-debugging-pipe", "--window-position=0,0", "--window-size=1024,768",
            "--no-first-run", "--no-default-browser-check", "--force-device-scale-factor=1",
            "--disable-gpu", "--disable-dev-shm-usage", "--disable-sync", "--disable-extensions",
            "--disable-background-networking", "--disable-default-apps", "--disable-component-update",
            "--disable-quic", "--disable-notifications", "--disable-breakpad", "--noerrdialogs",
            "--disable-features=MediaRouter,Translate,GlobalMediaControls,OptimizationHints",
            "--password-store=basic", "--disk-cache-size=10485760",
            "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
            "--proxy-server=http://127.0.0.1:18881", "--proxy-bypass-list=<-loopback>",
            "chrome://newtab/",
        ]
        child_in, self.pipe.writer = high_pipe()
        try:
            self.pipe.reader, child_out = high_pipe()
            try:
                actions = [(os.POSIX_SPAWN_OPEN, fd, "/dev/null", os.O_RDWR, 0) for fd in (0, 1, 2)]
                actions += [(os.POSIX_SPAWN_DUP2, child_in, 3), (os.POSIX_SPAWN_DUP2, child_out, 4)]
                self.pipe.pid = os.posix_spawn(CHROME, args, self.env, file_actions=actions,
                                               setpgroup=0, setsigdef=(signal.SIGPIPE,))
            finally:
                os.close(child_out)
        finally:
            os.close(child_in)
        os.set_blocking(self.pipe.writer, False)
        os.set_blocking(self.pipe.reader, False)
        # The first launch after a Pi reboot may have to read Chromium and
        # the font cache from SD. This is a ceiling, never a startup delay.
        self.pipe.deadline = time.monotonic() + 12.0
        self.pipe._rpc("Browser.setDownloadBehavior", behavior="deny")
        while time.monotonic() < self.pipe.deadline:
            for window in reversed(self.root.query_tree().children):
                try:
                    if window.get_attributes().map_state != X.IsViewable:
                        continue
                    bounds = window.get_geometry()
                    if bounds.width < 400 or bounds.height < 300:
                        continue
                    window.configure(x=0, y=0, width=WIDTH, height=HEIGHT, stack_mode=X.Above)
                    window.set_input_focus(X.RevertToPointerRoot, X.CurrentTime)
                    self.screen.sync()
                    self.window = self.capture.create_resource_object("window", window.id)
                    return
                except error.BadWindow:
                    continue
            time.sleep(0.045)
        raise TimeoutError("Chromium window startup")

    def close(self):
        if self.closed:
            return
        self.closed = True
        try:
            if self.noca:
                self.noca.close()
            self.pipe.close()
        finally:
            if self.framebuffer:
                self.framebuffer.close()
            for link in (self.screen, self.capture):
                if link is None:
                    continue
                try:
                    link.close()
                except (OSError, error.ConnectionClosedError):
                    pass
            if self.server:
                self.server.terminate()
                try:
                    self.server.wait(timeout=0.5)
                except subprocess.TimeoutExpired:
                    self.server.kill()
                    self.server.wait(timeout=0.5)
            if self.profile:
                self.profile.cleanup()

    def frame(self, preview=False, compact=False):
        if self.closed:
            return {}
        # Only the broker closes the engine, after both connections quiesce.
        if self.server.poll() is not None:
            return {"error": "failed"}
        death = select.poll()
        death.register(self.pipe.reader, select.POLLHUP | select.POLLERR)
        if death.poll(0):
            return {"error": "failed"}
        if self.framebuffer:
            raw = self.framebuffer.pixels()
        else:
            raw = self.capture_root.get_image(0, 0, WIDTH, HEIGHT, X.ZPixmap, 0xffffffff).data
        # Keep one immutable frame per desktop (3 MiB). Comparing bytes
        # exits at the first changed pixel and cannot lose a CRC collision.
        # During rapid motion, spend fewer bytes on transient pixels. Send a
        # single sharper version once motion ends, even if the screen is still.
        if raw == self.previous and (preview or not self.preview):
            return {}
        encoded = fastjpeg.encode(raw, preview, compact)
        if encoded is None:
            image = Image.frombytes("RGB", (WIDTH, HEIGHT), raw, "raw", "BGRX", 0, 1)
            output = io.BytesIO()
            quality, sampling = fastjpeg.settings(preview, compact)
            image.save(output, "JPEG", quality=quality, subsampling=sampling)
            if output.tell() > 740000:
                output = io.BytesIO()
                image.save(output, "JPEG", quality=min(quality - 8, 54), subsampling=2)
            if output.tell() > 740000:
                return {}
            encoded = output.getvalue()
        self.previous, self.preview = raw, preview
        # The X11 title is a synchronous round trip. Sample it less often
        # during continuous motion and always refresh on the sharp frame.
        now = time.monotonic()
        if not preview or now >= self.next_title:
            self.next_title = now + 0.12
            try:
                name = self.window.get_property(self.atom["_NET_WM_NAME"], self.atom["UTF8_STRING"], 0, 256)
                if name:
                    self.last_title = clipped(name.value.decode("utf8", "replace"), 460)
            except error.BadWindow:
                self.last_title = ""
        return {"title": self.last_title, "jpeg": base64.b64encode(encoded).decode("ascii")}

    def _key(self, name, mods=0):
        if type(mods) is not int or not 0 <= mods <= 15 or not isinstance(name, str):
            raise ValueError
        if name not in _KEYS and not (len(name) == 1 and name.isascii() and name.isalnum()):
            raise ValueError
        if mods & 10 and name.lower() in {"o", "s", "p", "u"}:
            raise ValueError
        if name == "plus":
            name, mods = "equal", mods | 1
        keys = []
        if mods & 10:
            keys.append("Control_L")
        if mods & 1:
            keys.append("Shift_L")
        if mods & 4:
            keys.append("Alt_L")
        keys.append(name)
        codes = [self.screen.keysym_to_keycode(XK.string_to_keysym(k)) for k in keys]
        if not all(codes):
            raise ValueError
        for code in codes:
            xtest.fake_input(self.screen, X.KeyPress, code)
        for code in reversed(codes):
            xtest.fake_input(self.screen, X.KeyRelease, code)

    def _text(self, value):
        if not isinstance(value, str) or not value or len(value.encode()) > 2048 or "\0" in value:
            raise ValueError
        # A committed run of text can contain multiple characters. Ctrl+V
        # reads the selection asynchronously, so an immediate Return can
        # overtake the edit. Queue short printable runs on the same XTEST
        # connection as Return. Map the whole run before emitting anything.
        if len(value) <= 96 and value.isascii() and value.isprintable():
            shift = self.screen.keysym_to_keycode(XK.XK_Shift_L)
            codes = []
            for char in value:
                key = next(((code, group) for code, group in self.screen.keysym_to_keycodes(ord(char))
                            if code and (group == 0 or group == 1 and shift)), None)
                if key is None:
                    break
                codes.append(key)
            else:
                for code, group in codes:
                    if group:
                        xtest.fake_input(self.screen, X.KeyPress, shift)
                    xtest.fake_input(self.screen, X.KeyPress, code)
                    xtest.fake_input(self.screen, X.KeyRelease, code)
                    if group:
                        xtest.fake_input(self.screen, X.KeyRelease, shift)
                return
        # The private display's clipboard is never linked to the Mac or Pi.
        # Serve this explicit paste once, then relinquish ownership immediately.
        atom = self.atom
        selection = atom["CLIPBOARD"]
        self.owner.set_selection_owner(selection, X.CurrentTime)
        self._key("v", 2)
        self.screen.flush()
        end = time.monotonic() + 0.6
        try:
            while time.monotonic() < end:
                if not self.screen.pending_events():
                    if not select.select([self.screen.fileno()], [], [], max(0, end-time.monotonic()))[0]:
                        break
                    continue
                request = self.screen.next_event()
                if request.type != X.SelectionRequest or request.selection != selection:
                    continue
                target, prop = request.target, request.property or request.target
                offered = [atom["UTF8_STRING"], atom["TEXT"], Xatom.STRING]
                if target == atom["TARGETS"]:
                    request.requestor.change_property(prop, Xatom.ATOM, 32, [target, *offered])
                elif target in offered:
                    data = value.encode("latin-1", "replace") if target == Xatom.STRING else value.encode()
                    request.requestor.change_property(prop, target, 8, data)
                else:
                    prop = X.NONE
                request.requestor.send_event(event.SelectionNotify(
                    time=request.time, requestor=request.requestor, selection=selection, target=target, property=prop))
                self.screen.flush()
                if target in offered:
                    return
        finally:
            self.owner.destroy()
            self.owner = self.root.create_window(0, 0, 1, 1, 0, X.CopyFromParent)
            self.screen.flush()

    def release_buttons(self):
        # A dropped WebSocket can interrupt a drag before the physical up
        # event. Release only buttons pressed by this temporary desktop.
        if self.closed or not self.held_buttons:
            return
        for button in self.held_buttons:
            xtest.fake_input(self.screen, X.ButtonRelease, button)
        self.held_buttons.clear()
        self.screen.flush()

    def command(self, req):
        if self.closed:
            return {"error": "expired"}
        op = req.get("op")
        try:
            if op == "navigate":
                if not public_url(req.get("url")):
                    return {"error": "blocked"}
                # Never type an assistant URL into whatever currently has focus.
                self.pipe.deadline = time.monotonic() + 2.5
                try:
                    self.noca.create_new_tab(self.pipe, req["url"])
                except (LiteError, EngineError, OSError, KeyError, ValueError, TypeError,
                        AttributeError, RecursionError):
                    # An ambiguous acknowledgement may follow a successful
                    # mutation. Preserve the stream for manual inspection.
                    return {"error": "failed"}
            elif op in ("pointer", "scroll"):
                x, y = req["x"], req["y"]
                if type(x) is not int or type(y) is not int or not (0 <= x < WIDTH and 0 <= y < HEIGHT):
                    raise ValueError
                if op == "scroll":
                    dy = req["dy"]
                    if type(dy) is not int or abs(dy) > 1500:
                        raise ValueError
                    xtest.fake_input(self.screen, X.MotionNotify, root=self.root, x=x, y=y)
                    for _ in range((abs(dy) + 95) // 96):
                        button = 5 if dy > 0 else 4
                        xtest.fake_input(self.screen, X.ButtonPress, button)
                        xtest.fake_input(self.screen, X.ButtonRelease, button)
                else:
                    button, phase = req.get("button", 0), req["phase"]
                    if type(button) is not int or not 0 <= button <= 2 or phase not in ("down", "up", "move"):
                        raise ValueError
                    xtest.fake_input(self.screen, X.MotionNotify, root=self.root, x=x, y=y)
                    if phase != "move":
                        xtest.fake_input(self.screen, X.ButtonPress if phase == "down" else X.ButtonRelease, button + 1)
                        if phase == "down":
                            self.held_buttons.add(button + 1)
                        else:
                            self.held_buttons.discard(button + 1)
            elif op == "key":
                self._key(req["key"], req.get("modifiers", 0))
            elif op == "text":
                self._text(req["text"])
            elif op in ("back", "forward", "reload", "stop"):
                self._key(*{"back": ("Left", 4), "forward": ("Right", 4), "reload": ("r", 2),
                            "stop": ("Escape", 0)}[op])
            else:
                raise ValueError
            self.screen.flush()
            return {}
        except (ValueError, KeyError, TypeError):
            return {"error": "blocked"}
