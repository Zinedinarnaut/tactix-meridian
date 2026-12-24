"""Disposable Chromium animation + wheel benchmark, local worker socket only.

sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - < fps_smoke.py

The worker sends base64 JPEG before Rust packs jpeg-v1. Return the same
activity ACK after validating each complete frame. No account, network page,
WAN transit, Rust WebSocket, client pixel decode or display time.
"""
import asyncio
import base64
import contextlib
import json
import math
import secrets
import statistics
import time
import uuid


def fixture(name):
    motion = "animation:slide 1.3s linear infinite alternate;" if name == "Motion" else ""
    html = f"""<!doctype html><title>Atlas{name}</title>
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
    <style>body{{margin:0;height:120000px;background:repeating-linear-gradient(
    #f7f9ff 0 29px,#adbcd5 30px 31px,#ebf3ff 32px 77px,#a4bdac 78px 80px)}}
    article{{position:fixed;top:30%;width:24vw;height:24vh;background:#5149bd;
    color:white;font:36px sans-serif;border-radius:24px;{motion}}}
    @keyframes slide{{from{{transform:translateX(0)}}to{{transform:translateX(74vw)}}}}
    </style><article>Atlas {name}</article>"""
    return "data:text/html;base64," + base64.b64encode(html.encode()).decode()


async def main():
    session = str(uuid.uuid4())
    reader, writer = await asyncio.open_unix_connection("/run/atlas-dot-browser.sock", limit=1 << 20)

    def send(op, **fields):
        writer.write(json.dumps(dict(op=op, **fields)).encode() + b"\n")

    async def receive():
        packet = json.loads(await reader.readline())
        if packet.get("session") != session or packet.get("error"):
            raise RuntimeError("Worker rejected the disposable stream")
        data = base64.b64decode(packet["jpeg"], validate=True)
        if not data.startswith(b"\xff\xd8\xff") or not data.endswith(b"\xff\xd9"):
            raise ValueError("Incomplete JPEG")
        send("activity")
        await writer.drain()
        return packet.get("title", ""), len(data)

    async def settle(duration):
        # Service in-flight frames during clipboard paste. Blocking ACKs here
        # would make the next workload start with a fictitious slow network.
        end = time.monotonic() + duration
        while time.monotonic() < end:
            try:
                await asyncio.wait_for(receive(), end - time.monotonic())
            except asyncio.TimeoutError:
                break

    async def open_fixture(name):
        send("key", key="l", modifiers=2)
        await settle(.15)
        send("text", text=fixture(name))
        await writer.drain()
        await settle(.6)  # X11 clipboard paste completes asynchronously.
        send("key", key="Return", modifiers=0)
        while "Atlas" + name not in (await receive())[0]:
            pass

    async def scroll(start, duration):
        for index in range(duration * 60):
            await asyncio.sleep(max(0, start + index / 60 - time.monotonic()))
            send("scroll", x=720, y=420, dy=96)
            await writer.drain()

    async def measure(name):
        await asyncio.wait_for(open_fixture(name), 12)
        warmup, duration = 1, 5
        start = time.monotonic()
        finish = start + warmup + duration
        task = asyncio.create_task(scroll(start, warmup + duration)) if name == "Scroll" else None
        samples, sizes = [], []
        try:
            while time.monotonic() < finish:
                try:
                    title, size = await asyncio.wait_for(receive(), finish - time.monotonic())
                except asyncio.TimeoutError:
                    break
                now = time.monotonic()
                if start + warmup <= now < finish and "Atlas" + name in title:
                    samples.append(now)
                    sizes.append(size)
        finally:
            if task:
                await task
        if len(samples) < 2:
            raise RuntimeError("No sustained Chromium changes during " + name)
        gaps = [1000 * (b - a) for a, b in zip(samples, samples[1:])]
        print(json.dumps({"scenario": name, "seconds": duration, "frames": len(samples),
                          "fps": len(samples) / duration, "p50_ms": round(statistics.median(gaps), 1),
                          "p95_ms": round(sorted(gaps)[math.ceil(.95 * len(gaps)) - 1], 1),
                          "jpeg_kib_s": round(sum(sizes) / 1024 / duration, 1)}), flush=True)

    try:
        send("stream", session=session, owner=secrets.token_hex(32))
        await asyncio.wait_for(receive(), 16)
        send("takeover")
        await measure("Motion")
        await measure("Scroll")
    finally:
        # Allow the broker to process close even with frames in flight.
        # A bare disconnect would leave a reconnectable desktop until expiry.
        with contextlib.suppress(OSError, asyncio.TimeoutError):
            send("close")
            await writer.drain()
            for _ in range(5):  # four pending frames plus close confirmation
                line = await asyncio.wait_for(reader.readline(), 2)
                if not line or json.loads(line) == {"session": session}:
                    break
        writer.close()
        with contextlib.suppress(OSError):
            await writer.wait_closed()


if __name__ == "__main__":
    asyncio.run(main())
