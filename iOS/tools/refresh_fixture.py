#!/usr/bin/env python3
"""Disposable loopback pages for Simulator reload and pull-to-refresh checks.

Run this script and use the JSON URL printed on stdout. Only GET /page advances
the counter; GET /status reports it without changing it. GET /form supplies an
editable form, and POST /form displays a receipt without storing submitted text.
The server reads no local files and makes no outbound requests.
"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from threading import Lock
from urllib.parse import urlsplit


STYLE = """
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
html { color-scheme: light dark; font: 17px -apple-system, sans-serif; }
body { margin: 0; background: #edf6f0; color: #14251f; }
header { position: sticky; top: 0; padding: 24px; background: #d5ecdd; }
h1 { font-size: 28px; margin: 0 0 12px; letter-spacing: -0.6px; }
main { padding: 24px; min-height: 2400px; box-sizing: border-box;
       background: repeating-linear-gradient(#edf6f0 0 299px, #dcebe1 300px 301px); }
article { max-width: 620px; }
p { line-height: 1.6; }
strong { font-size: 20px; }
a { color: #0d614b; }
label { display: block; margin-top: 20px; }
textarea, input { display: block; box-sizing: border-box; width: 100%;
                  margin-top: 8px; padding: 12px; font: inherit; }
textarea { min-height: 140px; }
button { margin-top: 20px; padding: 12px 18px; font: inherit; border-radius: 12px; }
.marker { margin-top: 520px; font-size: 20px; }
@media (prefers-color-scheme: dark) {
 body { background: #13221c; color: #e3efe7; }
 header { background: #253d31; }
 main { background: repeating-linear-gradient(#13221c 0 299px, #294234 300px 301px); }
 a { color: #a4ddbe; }
}
</style>
"""


def document(title, content):
    return ("<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">"
            + "<title>" + title + "</title>" + STYLE + "</head><body>"
            + content + "</body></html>").encode("utf-8")


class RefreshServer(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self):
        self.page_loads = 0
        self.counter_lock = Lock()
        super().__init__(("127.0.0.1", 0), RefreshHandler)

    def count(self, increment=False):
        with self.counter_lock:
            if increment:
                self.page_loads += 1
            return self.page_loads


class RefreshHandler(BaseHTTPRequestHandler):
    server_version = "AtlasRefreshFixture"

    def log_message(self, *_args):
        pass

    def send(self, status, body, content_type="text/html; charset=utf-8", head=False):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store, max-age=0")
        self.send_header("Pragma", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self'; form-action 'self'; base-uri 'none'")
        self.end_headers()
        if not head:
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_GET(self):
        self.route()

    def do_HEAD(self):
        self.route(head=True)

    def route(self, head=False):
        path = urlsplit(self.path).path
        if path == "/status":
            self.send(200, json.dumps({"loadCount": self.server.count()}).encode("utf-8"),
                      "application/json; charset=utf-8", head=head)
        elif path in ("/", "/page"):
            count = self.server.count(increment=path == "/page" and not head)
            body = document("Meridian refresh check", f"""
<header><h1>Meridian refresh check</h1><strong id="load-count">Page loads: {count}</strong></header>
<main><article><p>Pull down from the top to reload. The count increases only when
the browser requests this page again.</p><p>Scroll down, then return to the top
to check that ordinary scrolling does not reload the page.</p>
<p><a href="/form">Open editable form check</a></p>
<iframe title="Harmless embedded content" src="/frame" width="240" height="64"
style="max-width:100%;border:1px solid #96bda6;border-radius:12px"></iframe>
<p class="marker">Scroll marker one</p><p class="marker">Scroll marker two</p>
<p class="marker">Scroll marker three</p></article></main>""")
            self.send(200, body, head=head)
        elif path == "/frame":
            body = document("Embedded fixture content", "<p style=\"margin:12px\">Embedded content loaded.</p>")
            self.send(200, body, head=head)
        elif path == "/form":
            body = document("Meridian form check", """
<header><h1>Meridian editable form check</h1></header><main><article>
<p>Edit either field, then try pulling down. The browser should preserve edits.
Use disposable sample text only.</p><form action="/form" method="post">
<label>Title<input name="title" value="Refresh sample"></label>
<label>Notes<textarea name="notes">Keep this draft open.</textarea></label>
<button type="submit">Submit sample form</button></form>
<p><a href="/page">Return to refresh check</a></p>
<p class="marker">Form scroll marker</p></article></main>""")
            self.send(200, body, head=head)
        else:
            self.send(404, b"Not found", "text/plain; charset=utf-8", head=head)

    def do_POST(self):
        if urlsplit(self.path).path != "/form":
            self.send(404, b"Not found", "text/plain; charset=utf-8")
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = -1
        if not 0 <= length <= 16_384:
            self.close_connection = True
            self.send(413, b"Sample form too large", "text/plain; charset=utf-8")
            return
        self.rfile.read(length)
        self.send(200, document("Meridian form receipt", """
<header><h1>Sample form submitted</h1></header><main><article>
<p>No submitted text was saved. This is a POST response: pulling down should
preserve the page rather than resubmit the form.</p>
<p><a href="/page">Return to refresh check</a></p>
<p class="marker">Receipt scroll marker</p></article></main>"""))


if __name__ == "__main__":
    with RefreshServer() as server:
        base = "http://127.0.0.1:" + str(server.server_port)
        print(json.dumps({"url": base + "/page", "statusURL": base + "/status"}), flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
