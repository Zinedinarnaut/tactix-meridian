"""Loopback-only, generated pages for the isolated browser smoke test."""
import http.server
import json
import pathlib
import sys
from urllib.parse import urlparse

PAGE = """<!doctype html><meta charset="utf-8"><title>{title}</title>
<style>html,body{{margin:0;background:#116622;height:4000px;color:white}}
input{{position:absolute;left:10px;top:10px;height:44px;width:300px}}
p{{position:absolute;top:100px}}button{{position:absolute;top:180px;left:20px;height:44px}}</style>
<input id="entry"><p>Atlas sample content</p>
<button onclick="window.open('/popup','_blank')">Open popup</button>
<img id="embedded" style="position:absolute;left:360px;top:100px;width:100px;height:100px">
<a id="download" href="/download" style="position:absolute;left:360px;top:250px">Download file</a>
<script>
const image=document.createElement('canvas');image.width=35;image.height=37;
image.getContext('2d').fillRect(0,0,20,30);
document.querySelector('#embedded').src=image.toDataURL();
window.hitCount=0;document.addEventListener("click",()=>window.hitCount++)
if(location.pathname==='/first')document.cookie='fixture=present;path=/;max-age=600'
</script>"""

# Both origins stay on loopback. Use different hosts, since changing only
# the port would still be same-site. The unprotected run verifies the baseline.
SHIELDS = """<!doctype html><meta charset="utf-8"><title>Shields</title>
<div id="ad_banner" class="ad-unit">Advertisement</div><div id="story">Story</div>
<script src="/ordinary.js"></script>
<script src="/ads/cbr.js"></script>
<script src="/_tracking/test.js"></script>
<script src="/bounce.js"></script>
<script referrerpolicy="unsafe-url" src="http://127.0.0.1:{port}/foreign.js"></script>"""

SCRIPTS = {
    "/ordinary.js": "ordinary",
    "/foreign.js": "foreign",
    "/ads/cbr.js": "adScript",
    "/_tracking/test.js": "tracker",
    "/_tracking/redirected.js": "redirected",
}

class Fixture(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        path = urlparse(self.path).path
        if path == "/shields":
            body = SHIELDS.format(port=self.server.server_port).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
        elif path == "/bounce.js":
            body = b""
            self.send_response(302)
            self.send_header("Location", "/_tracking/redirected.js")
        elif path in SCRIPTS:
            flags = {"gpc": self.headers.get("Sec-GPC") == "1", "referrer": bool(self.headers.get("Referer")),
                     "cookie": "shieldsTest=first" in self.headers.get("Cookie", "")}
            body = f"window.{SCRIPTS[path]} = {json.dumps(flags)};".encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/javascript")
            if path == "/foreign.js":
                self.send_header("Set-Cookie", "shieldsTest=third;Path=/;SameSite=None;Secure")
        elif path == "/download":
            body = b"Atlas generated download\n"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="atlas-fixture.txt"')
        else:
            title = {"/first": "One", "/second": "Two", "/popup": "Popup", "/check": "Check"}.get(path)
            if title is None:
                self.send_error(404)
                return
            body = PAGE.format(title=title).encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

if __name__ == "__main__":
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        pathlib.Path(sys.argv[1]).write_text(str(server.server_port))
        server.serve_forever()
