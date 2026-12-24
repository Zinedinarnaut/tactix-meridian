"""Run as a member of atlas-dot-access. Uses no Atlas credentials."""
import base64
import hashlib
import json
import socket
import time
from uuid import uuid4

OWNER = hashlib.sha256(uuid4().bytes).hexdigest()
TAB = str(uuid4())


def call(op, owner=OWNER, **params):
    start = time.monotonic()
    with socket.socket(socket.AF_UNIX) as channel:
        channel.settimeout(12)
        channel.connect("/run/atlas-dot-browser.sock")
        packet = dict(owner=owner, session=TAB, op=op, **params)
        channel.sendall(json.dumps(packet).encode() + b"\n")
        with channel.makefile("rb") as stream:
            result = json.loads(stream.readline(1048576))
    assert result["session"] == TAB
    print(op, "took", round(time.monotonic() - start, 2), "s",
          result.get("error", "ok"), len(result.get("jpeg", "")), "frame bytes", flush=True)
    return result


def load(url):
    reply = call("navigate", url=url)
    for _ in range(6):
        if not reply.get("loading"):
            break
        reply = call("snapshot")
    assert reply.get("url", "").startswith(url)
    frame = base64.b64decode(reply["jpeg"], validate=True)
    assert frame.startswith(b"\xff\xd8\xff") and frame.endswith(b"\xff\xd9")
    return frame


def main():
    try:
        assert call("snapshot")["error"] == "expired"
        load("https://example.org/")
        assert call("snapshot", owner="a" * 64)["error"] == "expired"
        assert "example" in call("read")["text"].lower()
        load("https://example.org/#intro")
        assert "example" in call("read")["text"].lower()
        assert call("navigate", url="https://localhost/")["error"] == "blocked"
        assert call("navigate", url="https://192.168.0.1/")["error"] == "blocked"
        assert call("navigate", url="https://host.ts.net/")["error"] == "blocked"
        assert call("click", x=1, y=1).get("jpeg")
        frame = load("https://www.rfc-editor.org/rfc/rfc9110.txt")
        assert base64.b64decode(call("scroll", dy=620)["jpeg"]) != frame
        assert "jpeg" in call("back") or call("snapshot")["loading"]
    finally:
        call("close")
    assert call("snapshot")["error"] == "expired"
    print("Hosted browser checks passed.")


if __name__ == "__main__":
    main()
