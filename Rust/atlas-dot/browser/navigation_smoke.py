"""Time public HTTPS navigation in one disposable Dot desktop.

sudo -u nobody -g atlas-dot-access /usr/bin/python3 -I -B - --rounds 8 < navigation_smoke.py

Measures command to changed JPEG with the expected Chromium window title.
Includes network and worker capture, excludes model, Mac and full page load.
Use the same round count and worker conditions when comparing brokers.
"""
import argparse
import base64
import hashlib
import json
import math
import socket
import statistics
import time
import uuid


PAGES = (("https://example.org/", "Example Domain"),
         ("https://www.iana.org/help/example-domains", "Example Domains"))


def send(channel, **payload):
    channel.sendall(json.dumps(payload, separators=(",", ":")).encode() + b"\n")


def exercise(channel, stream, identity, rounds):
    last_jpeg = None

    def until(title=None, blocked=False):
        nonlocal last_jpeg
        previous = last_jpeg
        deadline = time.monotonic() + 16
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError("Expected browser event did not arrive")
            channel.settimeout(remaining)
            event = json.loads(stream.readline(1048576))
            if event.get("session") != identity["session"]:
                raise AssertionError("Mismatched session")
            if "error" in event:
                if blocked and event["error"] == "blocked":
                    return
                raise RuntimeError("Unexpected broker error")
            if "jpeg" not in event:
                continue
            jpeg = base64.b64decode(event["jpeg"], validate=True)
            if not jpeg.startswith(b"\xff\xd8\xff") or not jpeg.endswith(b"\xff\xd9"):
                raise ValueError("Incomplete JPEG")
            received = time.monotonic()
            send(channel, op="activity")
            last_jpeg = jpeg
            # Match the full page title. The two test titles differ by one letter.
            if not blocked and jpeg != previous and (
                    title is None or event.get("title") in (title, title + " - Chromium")):
                return received

    def navigate(index):
        url, title = PAGES[index % len(PAGES)]
        start = time.monotonic()
        send(channel, op="navigate", url=url)
        return round(1000 * (until(title) - start), 1)

    start = time.monotonic()
    send(channel, op="stream", **identity)
    first = round(1000 * (until() - start), 1)
    send(channel, op="takeover")
    send(channel, op="navigate", url=PAGES[0][0])
    until(blocked=True)
    send(channel, op="return")
    send(channel, op="pointer", x=12, y=80, phase="move", button=0)
    until(blocked=True)
    warmup = [navigate(i) for i in range(len(PAGES))]
    samples = [navigate(i) for i in range(rounds)]
    return {"first_frame_ms": first, "handoff": "passed", "warmup_ms": warmup,
            "samples_ms": samples, "p50_ms": round(statistics.median(samples), 1),
            "p95_ms": sorted(samples)[math.ceil(.95 * rounds) - 1]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--socket", default="/run/atlas-dot-browser.sock")
    parser.add_argument("--rounds", type=int, default=8, help="measured navigations after warmup")
    args = parser.parse_args()
    # Each navigation opens a tab in the temporary profile.
    if not 1 <= args.rounds <= 20:
        parser.error("--rounds must be between 1 and 20")
    identity = dict(session=str(uuid.uuid4()), owner=hashlib.sha256(uuid.uuid4().bytes).hexdigest())
    with socket.socket(socket.AF_UNIX) as channel:
        channel.settimeout(16)
        channel.connect(args.socket)
        with channel.makefile("rb") as stream:
            try:
                result = exercise(channel, stream, identity, args.rounds)
            finally:
                try:
                    channel.settimeout(3)
                    send(channel, op="close")
                    for _ in range(32):
                        event = json.loads(stream.readline(1048576))
                        if event == {"session": identity["session"]}:
                            break
                        if (not isinstance(event, dict) or "jpeg" not in event
                                or event.get("session") != identity["session"]):
                            raise ValueError("Unexpected close reply")
                    else:
                        raise TimeoutError("Missing close reply")
                except (OSError, ValueError):
                    # A broken stream normally keeps its profile for reconnection.
                    # Close only this disposable identity over a fresh connection.
                    stream.close()
                    channel.close()
                    with socket.socket(socket.AF_UNIX) as cleanup:
                        cleanup.settimeout(16)
                        cleanup.connect(args.socket)
                        send(cleanup, op="close", **identity)
                        with cleanup.makefile("rb") as reply:
                            event = json.loads(reply.readline(1048576))
                        if (event.get("session") != identity["session"]
                                or event.get("error") not in (None, "expired")):
                            raise RuntimeError("Could not confirm profile cleanup")
    print(json.dumps(result), flush=True)


if __name__ == "__main__":
    main()
