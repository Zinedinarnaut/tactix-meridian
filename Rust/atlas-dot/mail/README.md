# Dot mail on the Pi

One optional worker handles one dedicated mailbox for one owner. It polls IMAP read-only and submits replies via SMTP. It opens no public listener and has no access to Meridian conversations, browser sessions, tools or contacts. Installing the files leaves both polling and sending off.

## Before provisioning

- Create a separate, password-authenticated mailbox on your own mail server or with a mail host. Use an address you control. For a custom domain, set up its MX records, sending SPF, DKIM and DMARC with that server. The Pi's browser HTTPS hostname alone does not provide mail delivery.
- Use IMAP over TLS on port 993 and authenticated SMTP over TLS on port 465, with valid certificates. Both logins use the full Dot address and the same dedicated app password. Never use the owner's personal inbox or password. Use lower-case ASCII mailbox addresses.
- Confirm the receiving server strips forged local authentication results at ingress, generates its own checks and records the actual envelope addresses. Confirm the owner's sending provider enforces sender identities. **Do not enable replies if either condition is uncertain.** Domain authentication alone cannot prove control of an individual mailbox.
- Inspect a direct message from the owner in the dedicated mailbox. The worker requires exactly one each of `Delivered-To` (Dot address), `Return-Path` (owner address in angle brackets), and `Authentication-Results`. Record the trusted receiver ID before the first semicolon. The parser accepts a conservative subset with unique, unquoted properties and aligned passing results like the following.

```text
Authentication-Results: mx.example.net;
    dkim=pass header.d=example.org;
    spf=pass smtp.mailfrom=owner@example.org;
    dmarc=pass header.from=example.org
```

Unsupported formats, extra authentication headers and ambiguous results are skipped. Configure the receiver to generate compatible headers before use.

## Install and opt in

From this directory on a Pi with Python 3.10+ and systemd encrypted credentials, run the offline tests and install the disabled service.

```sh
python3 -B -m unittest
sudo ./install.sh
```

[mail.json.example](mail.json.example) shows the fields accepted by the provisioner over a private pipe. The required `enabled` flag confirms opt-in and `model: false` selects receipt-only replies. Leave the example unchanged. In a private Pi terminal, run the following once and enter the app password only in the hidden prompt. Configuration is encrypted with the host key under `/etc/atlas-dot-mail/mail.cred`. Keep root access and that machine's host key private.

```sh
sudo /usr/local/lib/atlas-dot-mail/provision.py
```

By default accepted emails get a simple receipt. Opting into AI replies grants this worker use of the Pi's existing encrypted model key and sends the accepted plain-text body, **including any quoted material**, to the cloud model. It uses that account's quota. Avoid sending private information or secrets. The worker filters some common credential formats but cannot identify all sensitive information.

Only when ready to permit automatic owner-only replies, start the timer.

```sh
sudo systemctl enable --now atlas-dot-mail.timer
systemctl status atlas-dot-mail.timer
systemctl show atlas-dot-mail.service -p Result -p ExecMainStatus -p ExecMainExitTimestamp
```

Wait for the first successful poll before testing. It skips existing messages. Use the same Dot address in Meridian. Send a **new** message from the configured owner to Dot only with subject `[Dot]` and a short question in the body. Allow a minute or two. A successful poll alone does not confirm SMTP delivery.

## Behavior and shutdown

- Human replies with `Re: [Dot]` must reference a response this worker sent to that owner within 30 days. Keep the original message ID intact. Each message stands alone. To ask about a forwarded thread, paste the relevant text into a fresh message.
- The worker accepts UTF-8 or ASCII plain text, optionally with one HTML alternative. It ignores HTML. No attachments, CCs, mailing lists, automatic replies or delegated senders. Maximum 64 KiB raw message, 3,600 bytes of plain text, and 24 hours old.
- Up to 24 sequential UID slots per poll. Reply limits are one per minute, five per hour and 15 per day. Throttled requests are skipped. The worker records a claim before contacting external services and skips retries after uncertain delivery. A UID validity change resets the baseline. The local ledger stores only hashes, timestamps and cursors. The mail host retains its own messages.
- To stop, run `sudo systemctl disable --now atlas-dot-mail.timer` and `sudo systemctl stop atlas-dot-mail.service`. To rotate, revoke the old app password and securely move the encrypted mail credential and optional `/etc/systemd/system/atlas-dot-mail.service.d/model.conf` out of their active paths. Run `sudo systemctl daemon-reload` and provision again. The ledger remains in place, so restarting the same account can process recent mail received while paused.
