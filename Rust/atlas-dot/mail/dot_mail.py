"""One bounded read-only IMAP poll. No access to Atlas profiles or tools."""
import hashlib
import http.client
import imaplib
import json
import os
import re
import smtplib
import sqlite3
import ssl
import sys
import time
from contextlib import closing
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from email.utils import formatdate, make_msgid
from pathlib import Path

MAX_RAW = 65536
MAX_TEXT = 3600
MAX_TICK = 24
DAY = 86400
HOST = re.compile(r"(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}")
MID = re.compile(r"<[A-Za-z0-9_.+-]{1,160}@[A-Za-z0-9.-]{1,128}>")
SENSITIVE = re.compile(r"(?i)\b(?:gsk_|sk-proj-|gh[pousr]_|xox[baprs]-|ctos_)[a-z0-9_-]{6,}|"
                       r"\b(?:password|passcode|otp|api[ _-]?key|access[ _-]?token)\s*[:=]|"
                       r"\bbearer\s+[a-z0-9_+.-]{8,}|-----BEGIN [A-Z ]*PRIVATE KEY-----")
RECEIPT = "Dot received your email. AI replies are turned off. No action was taken."
UNAVAILABLE = "Dot received your email but couldn’t generate a reply. No action was taken."


def config(data):
    if len(data) > 4096:
        raise ValueError()
    c = json.loads(data)
    fields = {"mailbox", "owner", "imap", "smtp", "authserv", "password", "enabled", "model"}
    if not isinstance(c, dict) or set(c) != fields or c["enabled"] is not True or type(c["model"]) is not bool:
        raise ValueError()
    for key in fields - {"password", "enabled", "model"}:
        if not isinstance(c[key], str) or not c[key].isascii():
            raise ValueError()
        c[key] = c[key].lower()
    for key in ("imap", "smtp", "authserv"):
        if not HOST.fullmatch(c[key]):
            raise ValueError()
    for key in ("owner", "mailbox"):
        local, _, domain = c[key].partition("@")
        if not re.fullmatch(r"[a-z0-9][a-z0-9_+.-]{0,63}", local) or ".." in local or local.endswith("."):
            raise ValueError()
        if len(c[key]) > 254 or not HOST.fullmatch(domain):
            raise ValueError()
    if c["mailbox"] == c["owner"] or not isinstance(c["password"], str) or not re.fullmatch(r"[ -~]{8,512}", c["password"]):
        raise ValueError()
    return c


def authenticated(raw, c):
    # Only provision receivers that discard forged local Authentication-Results
    # at ingress and enforce sender identities. Reject ambiguous header syntax.
    if not raw.isascii() or len(raw) > 4096 or any(ch in raw for ch in '"\\'):
        return False
    for _ in range(4):
        raw = re.sub(r"\([^()]*\)", " ", raw)
    if "(" in raw or ")" in raw:
        return False
    parts = [part.strip().lower() for part in raw.split(";")]
    if parts[0] != c["authserv"]:
        return False
    domain = c["owner"].split("@")[1]
    verified = set()
    for part in parts[1:]:
        fields = part.split()
        if not fields:
            continue
        method, _, result = fields[0].partition("=")
        if method not in {"spf", "dkim", "dmarc"}:
            continue
        if result != "pass" or method in verified:
            return False
        props = {}
        for token in fields[1:]:
            name, eq, value = token.partition("=")
            if not eq or name in props:
                return False
            props[name] = value
        if method == "spf" and props.get("smtp.mailfrom") != c["owner"]:
            return False
        if method == "dmarc" and props.get("header.from") != domain:
            return False
        if method == "dkim":
            if not ("header.d" in props or "header.i" in props):
                return False
            if props.get("header.d", domain) != domain or props.get("header.i", "@" + domain) not in {"@" + domain, c["owner"]}:
                return False
        verified.add(method)
    return verified == {"dkim", "spf", "dmarc"}


def acceptable_text(text):
    return (isinstance(text, str) and 0 < len(text.encode()) <= MAX_TEXT and not SENSITIVE.search(text)
            and all(ch.isprintable() or ch in "\t\n" for ch in text))


def question(blob, c, now, known_reply=None):
    """Return one fresh, direct, authenticated owner question or skip silently."""
    if not blob or len(blob) > MAX_RAW or b"\0" in blob:
        return None
    try:
        msg = BytesParser(policy=policy.default.clone(raise_on_defect=True)).parsebytes(blob)
        # Never trust sender-controlled encoded words as receiver trace fields.
        headers = {}
        for key, value in msg.raw_items():
            key = key.lower()
            if key.startswith(("list-", "resent-", "x-auto", "x-loop")) or key in {
                "precedence", "sender", "cc", "bcc", "reply-to",
                "return-receipt-to", "disposition-notification-to", "errors-to"
            }:
                return None
            headers.setdefault(key, []).append(re.sub(r"\r?\n[ \t]+", " ", value).strip())
        def one(name):
            (value,) = headers[name]
            return value
        if headers.get("auto-submitted", ["no"])[0].lower() != "no" or len(headers.get("auto-submitted", [])) > 1:
            return None
        if one("delivered-to").lower() != c["mailbox"] or one("return-path").lower() != "<" + c["owner"] + ">":
            return None
        if not authenticated(one("authentication-results"), c):
            return None
        for header, expected in (("from", c["owner"]), ("to", c["mailbox"])):
            one(header)
            field = msg[header]
            if field.defects or len(field.addresses) != 1 or field.addresses[0].addr_spec.lower() != expected:
                return None
        mid = one("message-id")
        if not MID.fullmatch(mid):
            return None
        if "in-reply-to" in headers or "references" in headers:
            # Human follow-ups must cite a recent response sent by this mailbox
            # to this owner. No routing, historical messages or metadata are
            # recovered from References. The owner must still authenticate.
            parent = one("in-reply-to")
            if not (known_reply and MID.fullmatch(parent) and known_reply(parent, now)
                    and re.fullmatch(r"Re: \[Dot\]", one("subject"), re.I)):
                return None
            if "references" in headers:
                refs = one("references").split()
                if not refs or len(refs) > 32 or refs[-1] != parent or not all(MID.fullmatch(x) for x in refs):
                    return None
        elif not re.fullmatch(r"\[Dot\](?: [^\r\n]{1,100})?", one("subject"), re.I):
            return None
        one("date")
        sent = msg["date"].datetime
        if not sent or not sent.tzinfo or not -300 <= now - sent.timestamp() <= DAY:
            return None
        # Most webmail clients also add an HTML alternative. Never render it,
        # fetch its URLs, or pass it to the model.
        parts = [msg]
        if msg.get_content_type() == "multipart/alternative":
            parts = list(msg.iter_parts())
            if len(parts) != 2 or parts[1].get_content_type() != "text/html":
                return None
        if any(part.defects or part.get_filename() or part.get_content_disposition() == "attachment"
               or part.get_all("Content-Type", []) and len(part.get_all("Content-Type")) != 1
               or len(part.get_all("Content-Transfer-Encoding", [])) > 1 for part in msg.walk()):
            return None
        body = parts[0]
        if body.get_content_type() != "text/plain" or body.get_content_charset("us-ascii") not in {"utf-8", "us-ascii"}:
            return None
        if body.get("Content-Transfer-Encoding", "7bit").lower() not in {"7bit", "8bit", "quoted-printable", "base64"}:
            return None
        text = body.get_content(errors="strict").replace("\r\n", "\n").strip()
        return (mid, text) if acceptable_text(text) and not body.defects else None
    except Exception:
        # Malformed or ambiguous mail must never produce a reply or a log of
        # attacker-controlled text.
        return None


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


class Ledger:
    """Only hashed IDs, timestamps and the IMAP high water mark are stored."""
    def __init__(self, db, c):
        self.db = db
        self.scope = digest(c["imap"] + "\n" + c["mailbox"] + "\n" + c["owner"])
        db.execute("CREATE TABLE IF NOT EXISTS cursors (scope TEXT PRIMARY KEY, epoch INTEGER, uid INTEGER)")
        db.execute("CREATE TABLE IF NOT EXISTS sent (digest TEXT PRIMARY KEY, claimed INTEGER NOT NULL)")
        db.execute("CREATE TABLE IF NOT EXISTS responses (digest TEXT PRIMARY KEY, issued INTEGER NOT NULL)")

    def record_reply(self, mid, now):
        with self.db:
            self.db.execute("DELETE FROM responses WHERE issued < ?", (now - 30 * DAY,))
            self.db.execute("INSERT OR IGNORE INTO responses VALUES (?,?)", (digest(self.scope + mid), now))

    def known_reply(self, mid, now):
        return self.db.execute("SELECT 1 FROM responses WHERE digest=? AND issued BETWEEN ? AND ?",
                               (digest(self.scope + mid), now - 30 * DAY, now)).fetchone() is not None

    def begin(self, epoch, next_uid):
        row = self.db.execute("SELECT epoch,uid FROM cursors WHERE scope=?", (self.scope,)).fetchone()
        if not row or row[0] != epoch:
            # First use or UIDVALIDITY reset must never send on old mail.
            with self.db:
                self.db.execute("INSERT OR REPLACE INTO cursors VALUES (?,?,?)", (self.scope, epoch, next_uid))
            return next_uid
        return row[1]

    def advance(self, uid, mid=None, now=0):
        # Claim BEFORE contacting Groq or SMTP. An uncertain delivery is never
        # retried. The timer starts only one instance, and SQL guards overlap.
        with self.db:
            changed = self.db.execute("UPDATE cursors SET uid=? WHERE scope=? AND uid<?", (uid, self.scope, uid))
            if not changed.rowcount or not mid:
                return False
            self.db.execute("DELETE FROM sent WHERE claimed < ?", (now - 3 * DAY,))
            for interval, limit in ((60, 1), (3600, 5), (DAY, 15)):
                count, = self.db.execute("SELECT count(*) FROM sent WHERE claimed>?", (now - interval,)).fetchone()
                if count >= limit:
                    return False
            return self.db.execute("INSERT OR IGNORE INTO sent VALUES (?,?)", (digest(mid.lower()), now)).rowcount == 1


def reply(c, mid, text):
    result = EmailMessage(policy=policy.SMTP)
    result["From"] = c["mailbox"]
    result["To"] = c["owner"]
    result["Subject"] = "Re: [Dot]"
    result["Date"] = formatdate(localtime=False)
    result["Message-ID"] = make_msgid(domain=c["mailbox"].split("@")[1])
    result["In-Reply-To"] = mid
    result["Auto-Submitted"] = "auto-replied"
    result["X-Auto-Response-Suppress"] = "All"
    result.set_content(text, charset="utf-8", cte="quoted-printable")
    return result


def model(text, key):
    body = json.dumps({
        "model": "openai/gpt-oss-120b", "reasoning_effort": "low",
        "include_reasoning": False, "max_completion_tokens": 750,
        "messages": [
            {"role": "system", "content": "You are Dot, the assistant in TACTIX Meridian from TACTIX Engineering. Answer this email briefly in plain text. You have no tools, browsing, memory, contacts or actions. Never claim to have taken an action. Never ask for credentials."},
            {"role": "user", "content": text}
        ]
    })
    conn = http.client.HTTPSConnection("api.groq.com", timeout=15, context=ssl.create_default_context())
    try:
        conn.request("POST", "/openai/v1/chat/completions", body, {
            "Content-Type": "application/json", "Authorization": "Bearer " + key})
        response = conn.getresponse()
        if response.status == 200:
            data = response.read(65537)
            if len(data) <= 65536:
                choice = json.loads(data)["choices"][0]
                answer = choice["message"]["content"].strip()
                if choice["finish_reason"] == "stop" and acceptable_text(answer):
                    return answer
    except Exception:
        pass
    finally:
        conn.close()
    return UNAVAILABLE


def deliver(c, message):
    with smtplib.SMTP_SSL(c["smtp"], 465, timeout=12, context=ssl.create_default_context()) as smtp:
        smtp.login(c["mailbox"], c["password"])
        # Authenticated submission uses the provisioned account as envelope
        # sender. Null-path bounces are rejected during inbound authentication.
        smtp.sendmail(c["mailbox"], [c["owner"]], message.as_bytes())


def check(response):
    status, data = response
    if status != "OK":
        raise ValueError()
    return data


def number(inbox, field):
    _, (value,) = inbox.response(field)
    if not value or not value.isdigit() or not 1 <= int(value) <= 0xffffffff:
        raise ValueError()
    return int(value)


def read_one(inbox, uid):
    parts = check(inbox.uid("FETCH", str(uid), "(UID BODY.PEEK[]<0.65537>)"))
    blobs = [p for p in parts if isinstance(p, tuple)]
    if not blobs:
        return None
    (prefix, blob), = blobs
    meta = b" ".join([prefix] + [part for part in parts if isinstance(part, bytes)])
    if re.findall(rb"\bUID (\d+)\b", meta, re.I) != [str(uid).encode()]:
        raise ValueError()
    return blob


def poll(inbox, c, db, key=None, generate=model, send=deliver, clock=time.time):
    check(inbox.select("INBOX", readonly=True))
    epoch = number(inbox, "UIDVALIDITY")
    next_uid = number(inbox, "UIDNEXT")
    ledger = Ledger(db, c)
    first = ledger.begin(epoch, next_uid)
    if first >= next_uid:
        return
    last = min(next_uid - 1, first + MAX_TICK - 1)
    (raw,) = check(inbox.uid("SEARCH", None, "UID", f"{first}:{last}"))
    ids = [int(token) for token in raw.split()]
    if len(ids) > MAX_TICK or any(i < first or i > last for i in ids):
        raise ValueError()
    for uid in sorted(set(ids)):
        now = int(clock())
        item = question(read_one(inbox, uid), c, now, ledger.known_reply)
        if not ledger.advance(uid + 1, item[0] if item else None, now):
            continue
        mid, text = item
        answer = generate(text, key) if c["model"] and key else RECEIPT
        response = reply(c, mid, answer)
        send(c, response)
        ledger.record_reply(str(response["Message-ID"]), now)
    ledger.advance(last + 1)


def main():
    os.umask(0o077)
    credentials = Path(os.environ["CREDENTIALS_DIRECTORY"])
    c = config((credentials / "mail").read_bytes())
    key = None
    if c["model"]:
        key = (credentials / "groq").read_text("ascii").strip()
        if not re.fullmatch(r"gsk_[A-Za-z0-9_-]{16,990}", key):
            raise ValueError()
    state = Path(os.environ["STATE_DIRECTORY"])
    if state.stat().st_mode & 0o077:
        raise ValueError()
    with closing(sqlite3.connect(state / "ledger.db")) as db:
        with imaplib.IMAP4_SSL(c["imap"], 993, ssl_context=ssl.create_default_context(), timeout=12) as inbox:
            check(inbox.login(c["mailbox"], c["password"]))
            poll(inbox, c, db, key)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        sys.exit("Dot mail unavailable. Check provisioning, provider access and the state directory.")
