"""Time Dot's isolated navigate / settle / read tool with public test pages."""
import argparse
import hashlib
import json
import socket
import statistics
import time
import uuid

from navigation_smoke import PAGES, send


def run(path):
    identity = dict(owner=hashlib.sha256(uuid.uuid4().bytes).hexdigest(), session=str(uuid.uuid4()))

    def call(op, **kwargs):
        with socket.socket(socket.AF_UNIX) as channel:
            channel.settimeout(12)
            channel.connect(path)
            send(channel, op=op, **identity, **kwargs)
            with channel.makefile("rb") as stream:
                frame = json.loads(stream.readline(1048576))
        if frame.get("session") != identity["session"] or frame.get("error"):
            raise RuntimeError("Worker rejected " + op)
        return frame

    def trial(url, title):
        start = time.monotonic()
        frame = call("navigate", url=url)
        for _ in range(3):
            if not frame.get("loading"):
                break
            frame = call("snapshot")
        if frame.get("loading") or frame.get("url") != url or frame.get("title") != title:
            raise RuntimeError("Unexpected research page")
        read = time.monotonic()
        content = call("read")
        stop = time.monotonic()
        if (content.get("loading") or content.get("url") != url or content.get("title") != title
                or "example" not in content.get("text", "").lower()):
            raise RuntimeError("Expected stable public page excerpt")
        return round(1000 * (stop - start), 1), round(1000 * (stop - read), 1)

    try:
        warmup = [trial(*page) for page in PAGES]
        samples = [trial(*page) for _ in range(3) for page in PAGES]
    finally:
        call("close")
    total, read = zip(*samples)
    print(json.dumps(dict(warmup_ms=warmup, samples_ms=samples,
                          median_total_ms=statistics.median(total),
                          median_read_ms=statistics.median(read))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--socket", default="/run/atlas-dot-browser.sock")
    run(parser.parse_args().socket)
