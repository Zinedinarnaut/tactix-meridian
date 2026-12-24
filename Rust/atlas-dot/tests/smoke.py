"""Isolated API test using only synthetic tokens and a disposable state directory."""
import base64
import hashlib
import http.client
import http.server
import json
import sys
import subprocess
import tempfile
import threading
import time
import uuid

HOST = "accounts.example"
DUMMY = "Bearer ctos_a_" + "M" * 43
DENIED = "Bearer ctos_a_" + "D" * 43


class SyntheticAccount(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        ok = (self.path == "/v1/browser/auth/me"
              and self.headers.get("Host") == HOST
              and self.headers.get("Authorization") in (DUMMY, DENIED))
        identity = "unlisted" if self.headers.get("Authorization") == DENIED else "fixture"
        value = {"user": {"id": identity, "scopes": ["browser:session"]}}
        body = json.dumps(value if ok else {"error": "invalid"}).encode()
        self.send_response(200 if ok else 401)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def call(method, path, body=None, token=DUMMY, status=200):
    conn = http.client.HTTPConnection("127.0.0.1", 8793, timeout=16)
    try:
        conn.request(method, path, None if body is None else json.dumps(body),
                     {"Host": HOST, "Authorization": token, "Content-Type": "application/json"})
        response = conn.getresponse()
        assert response.status == status, (method, path, response.status)
        if path != "/health":
            assert response.getheader("Cache-Control") == "private, no-store"
        return json.loads(response.read())
    finally:
        conn.close()


def handshake(path, expected, token=DUMMY, **extra):
    # Use the RFC 6455 example nonce and its known accept value.
    nonce = base64.b64encode(b"the sample nonce").decode("ascii")
    # Complete the upgrade but never send a tab ID or open the broker socket.
    conn = http.client.HTTPConnection("127.0.0.1", 8793, timeout=6)
    try:
        headers = {"Host": HOST, "Authorization": token, "Connection": "Upgrade",
                   "Upgrade": "websocket", "Sec-WebSocket-Version": "13",
                   "Sec-WebSocket-Key": nonce, **extra}
        conn.request("GET", path, headers=headers)
        response = conn.getresponse()
        assert response.status == expected, (path, response.status)
        assert response.getheader("Cache-Control") == "private, no-store"
        if expected == 101:
            assert response.getheader("Sec-WebSocket-Accept") == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo="
        response.close()
    finally:
        conn.close()


def smoke():
    for _ in range(60):
        assert child.poll() is None, "Test service exited. Check if port 8793 is in use."
        try:
            call("GET", "/health")
            break
        except ConnectionRefusedError:
            time.sleep(0.1)
    assert child.poll() is None
    assert "error" in call("GET", "/state", token=DENIED, status=403)
    assert call("GET", "/v1/browser/dot/state") == dict(jobs=[], outputs=[], canSummarize=False)
    uid = str(uuid.uuid4())
    for prefix in ("", "/v1/browser/dot"):
        # Never contact a real browser. Validate auth and reject malformed
        # commands before the Unix socket can be opened.
        path = prefix + "/browser"
        assert "error" in call("POST", path, dict(session=uid, op="snapshot"), token=DENIED, status=403)
        assert "error" in call("POST", path, dict(session=uid, op="click", x=1024, y=500), status=400)
        assert "error" in call("POST", path, dict(session=uid, op="snapshot", owner="other"), status=400)
        handshake(path + "/stream", 401, Origin="https://other.example")
        handshake(path + "/stream", 401, Host="other.example")
        handshake(path + "/stream?session=private", 401)
        handshake(path + "/stream", 403, token=DENIED)
        handshake(path + "/stream", 101)
        events = prefix + "/events"
        handshake(events, 401, Origin="https://other.example")
        handshake(events, 401, Host="other.example")
        handshake(events + "?message=private", 401)
        handshake(events, 403, token=DENIED)
        handshake(events, 101)
    job = dict(id=uid, prompt="Synthetic test", keywords="", kind="reminder",
               cadence="once", nextRun=int(time.time()))
    assert len(call("POST", "/jobs", job)["jobs"]) == 1
    for _ in range(25):
        outputs = call("GET", "/state")["outputs"]
        if outputs:
            break
        time.sleep(0.2)
    assert len(outputs) == 1 and outputs[0]["jobID"] == uid
    assert call("DELETE", "/v1/browser/dot/jobs/" + uid)["outputs"] == []
    print("Synthetic authenticated create, schedule, run, sync and delete passed.")


def hosted():
    # For an isolated systemd-run test namespace on the Pi. Only Chromium
    # goes online. The account fixture and Rust service have private loopback.
    tab = str(uuid.uuid4())
    def send(op, **args):
        result = call("POST", "/v1/browser/dot/browser", dict(session=tab, op=op, **args))
        assert result["session"] == tab
        return result
    try:
        view = send("navigate", url="https://example.org/")
        for _ in range(5):
            if not view.get("loading"):
                break
            view = send("snapshot")
        assert view.get("url") == "https://example.org/" and view["jpeg"].startswith("/9j/")
        assert "example" in send("read")["text"].lower()
    finally:
        send("close")
    assert send("snapshot")["error"] == "expired"
    print("Synthetic Atlas account → installed Rust relay → live Pi Chromium passed.")


if __name__ == "__main__":
    with http.server.HTTPServer(("127.0.0.1", 8791), SyntheticAccount) as account, tempfile.TemporaryDirectory() as directory:
        threading.Thread(target=account.serve_forever, daemon=True).start()
        live = sys.argv[1:] == ["--pi-browser"]
        child = subprocess.Popen(["/usr/local/bin/atlas-dot" if live else "target/debug/atlas-dot"], env={"ATLAS_ACCOUNT_HOST": HOST, "DOT_STATE_DIR": directory,
                    "ATLAS_DOT_OWNERS": hashlib.sha256(b"fixture").hexdigest()})
        try:
            smoke()
            if live:
                hosted()
        finally:
            child.terminate()
            child.wait(timeout=5)
            account.shutdown()
