"""Offline fixtures. No mailbox, credential, model or internet access."""
import json
import sqlite3
import ssl
import tempfile
import unittest
from email import policy
from email.message import EmailMessage
from email.parser import BytesParser
from email.utils import formatdate
from pathlib import Path
from unittest.mock import MagicMock, patch

import dot_mail as mail
import provision

NOW = 1_792_345_678
CONF = dict(owner="owner@example.org", mailbox="dot@example.net", imap="imap.example.net",
            smtp="smtp.example.net", authserv="mx.example.net", model=False,
            enabled=True, password="synthetic-only")
AUTH = ("mx.example.net; dkim=pass header.i=@example.org header.s=default; "
        "spf=pass (authorized sender) smtp.mailfrom=owner@example.org; "
        "dmarc=pass (p=reject) header.from=example.org")


def message(num=1, body="What is a compiler?", sent=NOW, **replace):
    msg = EmailMessage(policy=policy.SMTP)
    headers = {"Delivered-To": CONF["mailbox"], "Return-Path": "<owner@example.org>",
               "Authentication-Results": AUTH, "From": "The owner <owner@example.org>",
               "To": CONF["mailbox"], "Date": formatdate(sent, usegmt=True),
               "Subject": "[Dot] A question", "Message-ID": "<id%d@example.org>" % num}
    headers.update(replace)
    for field, value in headers.items():
        if value is not None:
            msg[field] = value
    msg.set_content(body)
    return msg


class Inbox:
    epoch = 92

    def __init__(self):
        self.items = {}
        self.operations = []

    def select(self, name, readonly):
        assert name == "INBOX" and readonly
        return "OK", [str(len(self.items)).encode()]

    def response(self, name):
        value = self.epoch if name == "UIDVALIDITY" else max(self.items, default=0) + 1
        return name, [str(value).encode()]

    def uid(self, command, *args):
        self.operations.append((command, args))
        if command == "SEARCH":
            assert args[:2] == (None, "UID")
            first, last = map(int, args[2].split(":"))
            return "OK", [" ".join(str(i) for i in self.items if first <= i <= last).encode()]
        assert command == "FETCH" and args[1] == "(UID BODY.PEEK[]<0.65537>)"
        uid = int(args[0])
        blob = self.items[uid][:65537]
        return "OK", [(("1 (UID %d BODY[]<0> {%d}" % (uid, len(blob))).encode(), blob), b")"]


class MailTests(unittest.TestCase):
    def setUp(self):
        # A regression cannot accidentally open a real socket.
        guard = patch("socket.create_connection", side_effect=AssertionError("network disabled"))
        guard.start()
        self.addCleanup(guard.stop)
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.inbox = Inbox()
        self.outbox = []
        self.c = CONF.copy()
        self.model = MagicMock(return_value="A compiler translates programs.")
        self.poll()

    def poll(self, now=NOW, send=None):
        mail.poll(self.inbox, self.c, self.db, "fake", self.model,
                  send or (lambda c, reply: self.outbox.append(reply)), lambda: now)

    def test_mail_example_uses_receipt_only_mode(self):
        sample = mail.config(Path(__file__).with_name("mail.json.example").read_bytes())
        self.assertFalse(sample["model"])
        self.assertTrue(sample["password"].startswith("REPLACE_"))
        for key in ("owner", "mailbox", "imap", "smtp", "authserv"):
            self.assertTrue(sample[key].endswith(".invalid"))

    def test_mailbox_requires_explicit_opt_in_and_plain_dns(self):
        self.assertEqual(mail.config(json.dumps(CONF)), CONF)
        for bad in [{"enabled": False}, {"enabled": 1}, {"owner": CONF["mailbox"]},
                    {"imap": "https://example.org"}, {"smtp": "127.0.0.1"}, {"model": "true"},
                    {"password": "short"}, {"owner": "me@example.net\nBcc: bad@example.net"},
                    {"authserv": "mx.example.net:443"}]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                mail.config(json.dumps({**CONF, **bad}))

    def test_provision_requires_installed_disabled_units(self):
        with patch("subprocess.run") as run:
            for status in ("enabled", "active", "", "not-found"):
                run.return_value.stdout = status
                with self.assertRaises(SystemExit):
                    provision.require_inactive()
            run.side_effect = [MagicMock(stdout=s) for s in ("disabled\n", "inactive\n", "inactive\n")]
            provision.require_inactive()

    def test_provision_encrypted_only_and_no_automatic_activation(self):
        with tempfile.TemporaryDirectory() as root, patch("os.geteuid", return_value=0), \
                patch("os.umask"), patch("sys.argv", ["provision.py"]), patch("builtins.print"), \
                patch("provision.settings", return_value=self.c), patch("provision.require_inactive"), \
                patch("provision.Path", side_effect=lambda p: Path(root, p.lstrip("/"))), \
                patch("subprocess.run") as run:
            credential = Path(root, "etc/atlas-dot-mail/mail.cred")
            credential.parent.mkdir(parents=True)
            run.side_effect = [MagicMock(stdout=b"encrypted"), OSError("synthetic reload failure")]
            with self.assertRaises(OSError):
                provision.provision()
            self.assertFalse(credential.exists())
            run.reset_mock()
            run.side_effect = [MagicMock(stdout=b"encrypted"), MagicMock()]
            provision.provision()
            self.assertEqual(credential.read_bytes(), b"encrypted")
            encrypt, reload = run.call_args_list
            self.assertEqual(encrypt.args[0][1:], ["encrypt", "--with-key=host", "--name=mail", "-", "-"])
            self.assertEqual(json.loads(encrypt.kwargs["input"]), CONF)
            self.assertEqual(reload.args[0], ["/usr/bin/systemctl", "daemon-reload"])
            with self.assertRaises(SystemExit):
                provision.provision()

    def test_plain_and_alternative_only(self):
        msg = message()
        self.assertEqual(mail.question(msg.as_bytes(), CONF, NOW), ("<id1@example.org>", "What is a compiler?"))
        msg.add_alternative("<p>hidden content</p>", subtype="html")
        self.assertEqual(mail.question(msg.as_bytes(), CONF, NOW)[1], "What is a compiler?")
        msg.add_attachment(b"ignored", maintype="application", subtype="octet-stream")
        self.assertIsNone(mail.question(msg.as_bytes(), CONF, NOW))
        for raw in (message(body="e" * 3601).as_bytes(), message(body="password: never").as_bytes(),
                    b"From: bad@example.org\r\n" + message().as_bytes(), b"x" * 65537, b"foo\x00bar"):
            self.assertIsNone(mail.question(raw, CONF, NOW))

    def test_reject_spoofs_missing_evidence_and_ambiguous_headers(self):
        cases = [None, AUTH.replace("mx.example.net", "other.example.net"),
                 AUTH.replace("spf=pass", "spf=fail"), AUTH.replace("dkim=pass", "dkim=none"),
                 AUTH.replace("dmarc=pass", "dmarc=fail"), AUTH.replace("header.from=example", "header.from=bad"),
                 AUTH.replace("header.i=@example", "header.i=@bad"), AUTH.replace("smtp.mailfrom=owner", "smtp.mailfrom=bad"),
                 AUTH.replace("smtp.mailfrom=owner@example.org", "(smtp.mailfrom=owner@example.org)"),
                 AUTH + "; spf=fail smtp.mailfrom=owner@example.org"]
        for raw in cases:
            with self.subTest(raw=raw):
                msg = message(**{"Authentication-Results": raw})
                self.assertIsNone(mail.question(msg.as_bytes(), CONF, NOW))
        msg = message()
        msg["Authentication-Results"] = AUTH
        self.assertIsNone(mail.question(msg.as_bytes(), CONF, NOW))

    def test_no_loops_or_other_senders_recipients_or_old_mail(self):
        for key, value in (("From", "owner@example.org <other@example.org>"),
                           ("From", "owner@example.org, extra@example.org"), ("To", "other@example.org"),
                           ("Reply-To", "other@example.org"), ("Return-Path", "<>"),
                           ("Auto-Submitted", "auto-replied"), ("List-Id", "list.example"),
                           ("Precedence", "bulk"), ("Cc", "other@example.org"),
                           ("X-Autoreply", "yes"), ("Subject", "Re: [Dot]"), ("Message-ID", None),
                           ("In-Reply-To", "<first@example.org>"), ("Delivered-To", None)):
            with self.subTest(key=key, value=value):
                self.assertIsNone(mail.question(message(**{key: value}).as_bytes(), CONF, NOW))
        for sent in (NOW - 86500, NOW + 301):
            self.assertIsNone(mail.question(message(sent=sent).as_bytes(), CONF, NOW))

    def test_owner_to_fixed_recipient_via_tls_mock(self):
        smtp = MagicMock()
        self.inbox.items[1] = message().as_bytes()
        with patch("smtplib.SMTP_SSL") as connection:
            connection.return_value.__enter__.return_value = smtp
            self.poll(send=mail.deliver)
        self.assertEqual(connection.call_args.args, ("smtp.example.net", 465))
        context = connection.call_args.kwargs["context"]
        self.assertTrue(context.check_hostname)
        self.assertEqual(context.verify_mode, ssl.CERT_REQUIRED)
        smtp.login.assert_called_once_with(CONF["mailbox"], CONF["password"])
        envelope, recipients, data = smtp.sendmail.call_args.args
        self.assertEqual((envelope, recipients), (CONF["mailbox"], [CONF["owner"]]))
        sent = BytesParser(policy=policy.default).parsebytes(data)
        self.assertEqual(sent["To"], CONF["owner"])
        self.assertEqual(sent["From"], CONF["mailbox"])
        self.assertEqual(sent["In-Reply-To"], "<id1@example.org>")
        self.assertEqual(sent["Auto-Submitted"], "auto-replied")
        self.assertEqual(sent.get_content().strip(), mail.RECEIPT)
        self.model.assert_not_called()
        self.assertIsNone(mail.question(data, CONF, NOW))

    def test_human_followup_requires_response_to_same_owner(self):
        self.inbox.items[1] = message().as_bytes()
        self.poll()
        parent = str(self.outbox[0]["Message-ID"])
        refs = {"Subject": "Re: [Dot]", "In-Reply-To": parent,
                "References": "<id1@example.org> " + parent}
        for i, changes in enumerate((
            {"From": "someone@example.org"}, {"Authentication-Results": None},
            {"Auto-Submitted": "auto-replied"}, {"In-Reply-To": "<other@example.net>"},
            {"In-Reply-To": None}, {"Subject": "Re: Project"}, {"References": "<other@example.net>"},
        ), start=2):
            self.inbox.items[i] = message(i, **{**refs, **changes}).as_bytes()
        self.poll(NOW + 90)
        self.assertEqual(len(self.outbox), 1)
        self.inbox.items[9] = message(9, **refs).as_bytes()
        self.poll(NOW + 180)
        self.assertEqual(len(self.outbox), 2)
        self.assertEqual(self.outbox[-1]["In-Reply-To"], "<id9@example.org>")
        self.assertFalse(mail.Ledger(self.db, {**self.c, "owner": "other@example.org"}).known_reply(parent, NOW))
        self.assertNotIn(parent, "\n".join(self.db.iterdump()))
        self.assertFalse(mail.Ledger(self.db, self.c).known_reply(parent, NOW + 31 * mail.DAY))

    def test_baseline_epoch_changes_and_replays(self):
        self.inbox.items[1] = message().as_bytes()
        self.inbox.epoch += 1
        self.poll()
        self.assertEqual(self.outbox, [])
        self.inbox.items[2] = message(2).as_bytes()
        self.poll()
        self.poll()
        self.inbox.items[3] = self.inbox.items[2]
        self.poll(NOW + 120)
        self.assertEqual(len(self.outbox), 1)
        dump = "\n".join(self.db.iterdump())
        for value in (CONF["mailbox"], CONF["owner"], "compiler", "id2@example.org", CONF["password"]):
            self.assertNotIn(value, dump)

    def test_ambiguous_smtp_failure_never_resends(self):
        self.c["model"] = True
        self.inbox.items[1] = message().as_bytes()
        with self.assertRaises(TimeoutError):
            self.poll(send=MagicMock(side_effect=TimeoutError()))
        self.inbox.items[2] = self.inbox.items[1]
        self.poll(NOW + 90)
        self.model.assert_called_once_with("What is a compiler?", "fake")
        self.assertEqual(self.outbox, [])

    def test_limits_before_model_and_delivery(self):
        self.c["model"] = True
        for i in range(1, 22):
            self.inbox.items[i] = message(i).as_bytes()
            self.poll(NOW + ((i - 1) // 7) * 3601 + ((i - 1) % 7) * 61)
        self.inbox.items[22] = message(22).as_bytes()
        self.poll(NOW + 14400)
        self.assertEqual(len(self.outbox), 15)
        self.assertEqual(self.model.call_count, 15)
        self.assertIn("translates", self.outbox[0].get_content())
        self.inbox.items[23] = message(23, sent=NOW + 86500).as_bytes()
        self.poll(NOW + 86500)
        self.inbox.items[24] = message(24, sent=NOW + 86501).as_bytes()
        self.poll(NOW + 86501)
        self.assertEqual(len(self.outbox), 16)

    def test_model_has_no_tools_or_mail_metadata_and_rejects_redirects(self):
        with patch("http.client.HTTPSConnection") as https:
            client = https.return_value
            response = client.getresponse.return_value
            response.status = 302
            self.assertEqual(mail.model("hello", "fake"), mail.UNAVAILABLE)
            response.status = 200
            response.read.return_value = json.dumps({"choices": [
                {"finish_reason": "stop", "message": {"content": "Hi!"}}]}).encode()
            self.assertEqual(mail.model("hello", "fake"), "Hi!")
            self.assertEqual(https.call_args.args, ("api.groq.com",))
            _, _, body, _ = client.request.call_args.args
            self.assertNotIn("tools", json.loads(body))
            self.assertNotIn(CONF["owner"], body)
            self.assertEqual(json.loads(body)["messages"][-1], {"role": "user", "content": "hello"})


if __name__ == "__main__":
    unittest.main()
