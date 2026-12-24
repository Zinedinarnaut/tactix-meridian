"""Paired Chromium command timings in a new disposable worker desktop.

Run beside desktop.py inside the isolated worker environment with
python3 -B controller_smoke.py. No broker socket, account or page data.
Times end at command acknowledgement, before verification and cleanup.
They do not measure network, rendering, model inference or page readiness.
"""
import json
import statistics
import time

from desktop import Desktop


URL = "https://example.org/"


def pages(pipe):
    pipe.deadline = time.monotonic() + 2.5
    targets = pipe._rpc("Target.getTargets")["targetInfos"]
    return {item["targetId"] for item in targets if item["type"] == "page"}


def measure(desk, original, method):
    # Yield between trials so the preceding tab can finish shutting down.
    time.sleep(0.12)
    if pages(desk.pipe) != original:
        raise AssertionError("Desktop changed between trials")
    if method == "direct":
        start = time.monotonic()
        desk.pipe.deadline = time.monotonic() + 2.5
        result = desk.pipe._rpc("Target.createTarget", url=URL, background=False)
        elapsed = time.monotonic() - start
    else:
        start = time.monotonic()
        result = desk.command({"op": "navigate", "url": URL})
        elapsed = time.monotonic() - start
    if result.get("error"):
        raise RuntimeError("Navigation command rejected")

    current = pages(desk.pipe)
    added = current - original
    if not original <= current or len(added) != 1:
        raise AssertionError("Expected exactly one additional page")
    target = added.pop()
    if method == "direct" and result["targetId"] != target:
        raise AssertionError("Created target did not match")
    desk.pipe.deadline = time.monotonic() + 2.5
    desk.pipe._rpc("Target.closeTarget", targetId=target)
    # Chromium acknowledges close before the target necessarily disappears.
    end = time.monotonic() + 2.5
    while pages(desk.pipe) != original:
        if time.monotonic() >= end:
            raise AssertionError("Could not restore original page set")
        time.sleep(0.025)
    return elapsed * 1000


def benchmark(desk):
    original = pages(desk.pipe)
    if not original:
        raise AssertionError("Missing initial desktop page")
    methods = ("direct", "controller")
    for method in methods:
        measure(desk, original, method)
    pairs = []
    for i in range(10):
        order = methods if i % 2 else methods[::-1]
        pair = {name: measure(desk, original, name) for name in order}
        pairs.append(pair)
    session = desk.noca
    history = session.store.status(session.session_id, limit=12)
    if (len(history["requests"]) != 11 or history["error_count"]
            or any(r["path"] != "/navigation/create_new_tab" or r["status_code"] != 200
                   for r in history["requests"])):
        raise AssertionError("NOCA Lite did not confirm the expected browser actions")
    return {
        "verified_including_warmup": len(history["requests"]),
        "pairs_ms": [{"first": next(iter(pair)), **{k: round(v, 3) for k, v in pair.items()}}
                     for pair in pairs],
        "median_ms": {k: round(statistics.median(p[k] for p in pairs), 3) for k in methods},
        "median_controller_minus_direct_ms": round(statistics.median(
            p["controller"] - p["direct"] for p in pairs), 3),
    }


def main():
    desk = Desktop()
    try:
        report = benchmark(desk)
    finally:
        desk.close()
    print(json.dumps(report), flush=True)


if __name__ == "__main__":
    main()
