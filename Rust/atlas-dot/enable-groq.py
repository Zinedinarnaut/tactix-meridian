"""One-time provisioning on the Pi. Read a dedicated key from a private pipe."""
import http.client
import json
import os
import pathlib
import re
import stat
import subprocess
import sys

os.umask(0o077)
root = pathlib.Path("/etc/atlas-dot")
credential = root / "groq.cred"
dropin = pathlib.Path("/etc/systemd/system/atlas-dot.service.d/groq.conf")
if os.geteuid() != 0 or not stat.S_ISFIFO(os.fstat(0).st_mode):
    sys.exit("Requires root and a private input pipe.")
if credential.exists() or dropin.exists():
    sys.exit("Existing credentials preserved.")
key = sys.stdin.buffer.read(1025).strip()
if not re.fullmatch(rb'gsk_[A-Za-z0-9_-]{16,990}', key):
    sys.exit("No valid input was received. No change made.")

def check():
    conn = http.client.HTTPSConnection("api.groq.com", timeout=12)
    try:
        conn.request("GET", "/openai/v1/models", headers={
            "Authorization": "Bearer " + key.decode("ascii"),
            "User-Agent": "Atlas-Dot-Setup/1.0"
        })
        response = conn.getresponse()
        if response.status != 200:
            sys.exit(f"Groq model check returned HTTP {response.status}. No change made.")
        if not any(model.get("id") == "openai/gpt-oss-120b" for model in json.loads(response.read(524288))["data"]):
            sys.exit("This key cannot access the required model. No change made.")
    except Exception:
        sys.exit("Could not confirm Groq access. No change made.")
    finally:
        conn.close()

check()
root.mkdir(mode=0o700, exist_ok=True)
dropin.parent.mkdir(mode=0o755, exist_ok=True)
subprocess.run(["systemd-creds", "encrypt", "--with-key=host", "--name=groq", "-", str(credential)],
               input=key, check=True)
del key
credential.chmod(0o600)
with dropin.open("x") as f:
    f.write("[Service]\nLoadCredentialEncrypted=groq:/etc/atlas-dot/groq.cred\nRuntimeDirectory=atlas-dot\nRuntimeDirectoryMode=0700\nExecStartPre=/usr/bin/install -m 0400 %d/groq %t/atlas-dot/groq\nEnvironment=DOT_GROQ_KEY_FILE=%t/atlas-dot/groq\n")
subprocess.run(["systemctl","daemon-reload"], check=True)
subprocess.run(["systemctl","restart","atlas-dot.service"], check=True)
print("Model access verified. Encrypted service credential installed.")
