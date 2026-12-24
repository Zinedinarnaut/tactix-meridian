#!/usr/bin/env python3
"""Serve generated local pages for the native Chromium integration check."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sys

class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        title = {"/first": "First page", "/private": "Private page", "/next": "Next page"}.get(self.path, "Fixture")
        body = (f"<!doctype html><title>{title}</title><h1>Native Chromium engine</h1>"
                "<script>window.smokeAnswer=42</script>").encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def log_message(self, *args):
        pass

server = HTTPServer(("127.0.0.1", 0), Handler)
Path(sys.argv[1]).write_text(str(server.server_port))
server.serve_forever()
