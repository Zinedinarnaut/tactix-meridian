#!/usr/bin/env python3
"""Put the configured public account origin in the app before code signing."""
import json
import os
from pathlib import Path
import plistlib
import sys
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]

def configured_origin():
    value = os.environ.get("CTOS_ACCOUNT_SERVICE_URL")
    profile = ROOT / ".private/account-service.json"
    if not value and profile.is_file():
        value = json.loads(profile.read_text())["url"]
    if not value:
        return None
    parts = urlsplit(value)
    if parts.port is not None and not 1 <= parts.port <= 65535:
        raise ValueError("The signed account port is invalid.")
    if (parts.scheme != "https" or not parts.hostname or parts.username or parts.password
            or parts.query or parts.fragment or parts.path not in ("", "/")):
        raise ValueError("The signed account service configuration requires an HTTPS origin.")
    return "https://" + parts.netloc.lower()

if __name__ == "__main__":
    path = Path(sys.argv[1])
    info = plistlib.loads(path.read_bytes())
    value = configured_origin()
    if value:
        info["CTOSAccountServiceURL"] = value
        info["CTOSAccountServiceIsTemporary"] = urlsplit(value).hostname.endswith(".trycloudflare.com")
    path.write_bytes(plistlib.dumps(info))
