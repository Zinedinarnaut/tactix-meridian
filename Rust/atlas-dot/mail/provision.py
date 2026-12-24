#!/usr/bin/python3 -I
"""One-time, local opt-in. Never places a password in argv, env or a temp file."""
import getpass
import json
import os
import stat
import subprocess
import sys
import warnings
from pathlib import Path

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from dot_mail import config


def settings():
    if stat.S_ISFIFO(os.fstat(0).st_mode):
        return config(sys.stdin.buffer.read(4097))
    if not sys.stdin.isatty() or not sys.stderr.isatty():
        raise ValueError()
    print("Use a dedicated mailbox. Replies only go to the exact owner address.")
    print("The receiving provider must remove forged local Authentication-Results fields.")
    print("The sending provider must enforce sender identities. Read the mail README first.")
    c = {key: input(prompt).strip() for key, prompt in (
        ("mailbox", "Dedicated Dot address: "), ("owner", "Owner address: "),
        ("imap", "IMAP TLS host (993): "), ("smtp", "SMTP TLS host (465): "),
        ("authserv", "Trusted receiver authserv-id: "))}
    c["model"] = input("Send accepted email text to the cloud model using the Pi key? [y/N] ").strip().lower() == "y"
    c["enabled"] = input("Provision owner-only replies? Type ENABLE to continue: ").strip() == "ENABLE"
    if not c["enabled"]:
        raise ValueError()
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        c["password"] = getpass.getpass("Dedicated mailbox app password: ")
    return config(json.dumps(c))


def require_inactive():
    for query, unit, expected in (
        ("is-enabled", "atlas-dot-mail.timer", "disabled"),
        ("is-active", "atlas-dot-mail.timer", "inactive"),
        ("is-active", "atlas-dot-mail.service", "inactive"),
    ):
        result = subprocess.run(["/usr/bin/systemctl", query, unit], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, text=True)
        if result.stdout.strip() != expected:
            sys.exit("Install Dot mail first. Stop the worker and disable the timer before provisioning.")


def provision():
    os.umask(0o077)
    if os.geteuid() or len(sys.argv) != 1:
        sys.exit("Run as root with no arguments. Use a private terminal or pipe.")
    credential = Path("/etc/atlas-dot-mail/mail.cred")
    dropin = Path("/etc/systemd/system/atlas-dot-mail.service.d/model.conf")
    key = Path("/etc/atlas-dot/groq.cred")
    if any(p.exists() or p.is_symlink() for p in (credential, dropin)):
        sys.exit("Existing configuration preserved. Stop the timer before rotating credentials.")
    require_inactive()
    c = settings()
    if c["model"] and not key.is_file():
        sys.exit("No Pi model credential. Provision the Pi key separately or choose receipt-only mode.")
    encrypted = subprocess.run(
        ["/usr/bin/systemd-creds", "encrypt", "--with-key=host", "--name=mail", "-", "-"],
        input=json.dumps(c).encode(), check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
    if not encrypted:
        raise ValueError()
    require_inactive()
    created = []
    try:
        if c["model"]:
            dropin.parent.mkdir(mode=0o755, exist_ok=True)
            with dropin.open("x") as f:
                created.append(dropin)
                f.write(f"[Service]\nLoadCredentialEncrypted=groq:{key}\n")
        with credential.open("xb") as f:
            created.append(credential)
            f.write(encrypted)
        subprocess.run(["/usr/bin/systemctl", "daemon-reload"], check=True)
    except (Exception, KeyboardInterrupt):
        for path in reversed(created):
            path.unlink(missing_ok=True)
        raise
    print("Encrypted configuration saved. No mail was accessed. Enable the mail timer separately.")


if __name__ == "__main__":
    try:
        provision()
    except (Exception, KeyboardInterrupt):
        sys.exit("Provisioning stopped. Check the configuration, installation and systemd credentials.")
