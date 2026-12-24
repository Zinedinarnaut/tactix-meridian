#!/bin/sh
# Install code and disabled units only. Running this does not read or send mail.
set -eu
cd "$(dirname "$0")"
test "$(id -u)" = 0 || { echo 'Run as root.' >&2; exit 1; }
test -x /usr/bin/systemd-creds && test -x /usr/bin/python3 || { echo 'Requires Python 3 and systemd-creds.' >&2; exit 1; }
dest=/usr/local/lib/atlas-dot-mail
if systemctl is-active --quiet atlas-dot-mail.timer || systemctl is-enabled --quiet atlas-dot-mail.timer ||
   systemctl is-active --quiet atlas-dot-mail.service; then
    echo 'Stop and disable the existing mail timer, then stop its worker before updating.' >&2
    exit 1
fi
install -d -m 0755 "$dest"
install -d -m 0700 /etc/atlas-dot-mail
install -m 0644 dot_mail.py "$dest/dot_mail.py"
install -m 0755 provision.py "$dest/provision.py"
install -m 0644 atlas-dot-mail.service atlas-dot-mail.timer /etc/systemd/system/
systemctl daemon-reload
echo 'Dot mail installed. Timer remains disabled.'
