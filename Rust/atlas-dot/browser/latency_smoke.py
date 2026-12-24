"""Worker-only Chromium input benchmark. No account, public sites or personal profile.

sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - < latency_smoke.py
Times cover the local broker, Chromium and a complete changed JPEG with the
expected tab title. They exclude WAN, the account proxy and the Mac renderer.
"""
import hashlib
import json
import math
import socket
import statistics
import time
import uuid


def main():
    now = time.monotonic
    session = str(uuid.uuid4())
    owner = hashlib.sha256(uuid.uuid4().bytes).hexdigest()
    with socket.socket(socket.AF_UNIX) as channel:
        channel.settimeout(16)
        channel.connect("/run/atlas-dot-browser.sock")
        with channel.makefile("rb") as stream:
            def send(**message):
                channel.sendall(json.dumps(message, separators=(",", ":")).encode() + b"\n")

            def frame_until(marker):
                end = now() + 15
                while now() < end:
                    obj = json.loads(stream.readline(1048576))
                    if obj.get("session") != session:
                        raise AssertionError("Mismatched session")
                    if obj.get("error"):
                        raise RuntimeError(obj["error"])
                    if obj.get("jpeg"):
                        received = now()
                        send(op="activity")
                        if marker in obj.get("title", "").lower():
                            return received
                raise TimeoutError("No matching frame for " + marker)

            def key(name, modifiers=8):
                send(op="key", key=name, modifiers=modifiers)

            def run(count, burst):
                samples = []
                for index in range(count):
                    time.sleep(0.12 + index % 5 * 0.017)
                    history = index % 2 == 0
                    start = now()
                    if burst:
                        for x in range(120, 184):
                            send(op="pointer", x=x, y=250, phase="move", button=0)
                    # Two neighboring tabs, independent of whether Chromium
                    # reused the original New Tab page when it opened History.
                    key("Tab", 3 if history else 2)
                    end = frame_until("history" if history else "new tab")
                    samples.append(round(1000 * (end - start), 1))
                print(json.dumps({"moves_before_key": 64 if burst else 0, "samples_ms": samples,
                                  "p50_ms": round(statistics.median(samples), 1),
                                  "p95_ms": sorted(samples)[math.ceil(.95 * count)-1]}), flush=True)

            start = now()
            send(op="stream", session=session, owner=owner)
            try:
                first = frame_until("")
                print("first_frame_ms", round(1000 * (first - start), 1), flush=True)
                send(op="takeover")
                key("h")
                frame_until("history")
                key("t")
                frame_until("new tab")
                # Let the two local pages finish initializing before timing.
                time.sleep(0.8)
                run(14, False)
                run(10, True)
            finally:
                try:
                    send(op="close")
                except OSError:
                    pass


if __name__ == "__main__":
    main()
