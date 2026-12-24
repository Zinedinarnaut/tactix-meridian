"""Interactive Chromium smoke test with a random disposable identity."""
import base64
import hashlib
import json
import socket
import time
import uuid


def exercise(send, receive):
    def until(condition, timeout=12):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            event = receive()
            if condition(event):
                return event
            if "error" in event:
                raise RuntimeError(event["error"])
        raise TimeoutError()

    def titled(title):
        return until(lambda event: title in event.get("title", "").lower() and "jpeg" in event)
    first = until(lambda obj: bool(obj.get("jpeg")))
    assert base64.b64decode(first["jpeg"], validate=True)[:3] == b"\xff\xd8\xff"
    print("Chromium frame received.", flush=True)
    send(op="key", key="l", modifiers=2)
    until(lambda obj: obj.get("error") == "blocked")
    send(op="navigate", url="https://example.org/")
    titled("example domain")
    print("Clare navigation succeeded.", flush=True)
    send(op="takeover")
    send(op="navigate", url="https://example.com/")
    until(lambda obj: obj.get("error") == "blocked")
    send(op="key", key="t", modifiers=8)
    titled("new tab")
    send(op="key", key="l", modifiers=8)
    send(op="text", text="https://example.com/")
    send(op="key", key="Return", modifiers=0)
    titled("example domain")
    print("Handoff, native tab, address entry and Enter passed.", flush=True)
    send(op="return")
    send(op="pointer", phase="down", x=12, y=80, button=0)
    until(lambda obj: obj.get("error") == "blocked")
    print("Return control passed.", flush=True)


def main():
    tab = str(uuid.uuid4())
    owner = hashlib.sha256(uuid.uuid4().bytes).hexdigest()
    with socket.socket(socket.AF_UNIX) as channel:
        channel.settimeout(14)
        channel.connect("/run/atlas-dot-browser.sock")
        with channel.makefile("rb") as stream:
            def send(**payload):
                channel.sendall(json.dumps(payload).encode() + b"\n")
            def receive():
                obj = json.loads(stream.readline(1048576))
                assert obj["session"] == tab
                return obj
            send(op="stream", owner=owner, session=tab)
            try:
                exercise(send, receive)
            finally:
                send(op="close")


if __name__ == "__main__":
    main()
