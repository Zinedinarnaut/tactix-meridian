"""Exercise Capture.run with synthetic changed frames on the local event loop.

python3 -B cadence_smoke.py

Includes thread dispatch, the specified simulated capture time, JSON framing,
timers and ordered decode acknowledgements. No display, network or account.
This measures worker pacing, not real JPEG throughput or end-to-end FPS.
"""
import asyncio
import json
import math
import statistics
import time
from types import SimpleNamespace

from broker import Capture, Tab


async def measure(name, encode_ms, ack_ms, *, seconds=2.0):
    loop = asyncio.get_running_loop()
    sent, handles = [], []
    last_ack = peak = compact_frames = 0

    def frame(preview=False, compact=False):
        nonlocal compact_frames
        time.sleep(encode_ms / 1000)
        compact_frames += int(compact)
        return {"jpeg": "x" * 16384}

    def write(_):
        nonlocal last_ack, peak
        peak = max(peak, len(capture.pending))
        now = loop.time()
        # ACKs on one WebSocket stay ordered even when latency fluctuates.
        last_ack = max(last_ack + 0.0001, now + ack_ms[len(sent) % len(ack_ms)] / 1000)
        handles.append(loop.call_at(last_ack, capture.decoded))
        sent.append(now)

    def stop():
        capture.stopping = True
        capture.wake.set()

    writer = SimpleNamespace(write=write, drain=lambda: asyncio.sleep(0))
    capture = Capture("synthetic", Tab(SimpleNamespace(frame=frame, closed=False)), writer)
    capture.decoded()
    capture.changed("scroll")
    handles.append(loop.call_later(seconds, stop))
    try:
        await capture.run()
    finally:
        for handle in handles:
            handle.cancel()
    gaps = [1000 * (right - left) for left, right in zip(sent, sent[1:])]
    if not gaps or peak > 4:
        raise AssertionError("No cadence or too many pending frames")
    return {"scenario": name, "frames": len(sent), "fps": round(1000 / statistics.mean(gaps), 1),
            "p50_ms": round(statistics.median(gaps), 1),
            "p95_ms": round(sorted(gaps)[math.ceil(len(gaps) * .95) - 1], 1),
            "peak_pending": peak, "compact": compact_frames}


async def main():
    for scenario in [("nearby", 3, [9]), ("stable WAN", 3, [50]),
                     ("slow encoder", 26, [9]), ("jitter", 3, [18, 113, 21, 68])]:
        print(json.dumps(await measure(*scenario)), flush=True)


if __name__ == "__main__":
    asyncio.run(main())
