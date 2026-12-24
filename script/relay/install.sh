#!/bin/bash
# Run once on a private Linux exit host, next to the socket, service and
# browser/egress.py from Rust/atlas-dot. Only a public, dedicated key belongs here.
set -euo pipefail
cd "$(dirname "$0")"
test "$EUID" = 0
test -x /usr/bin/nc
/usr/bin/nc -h 2>&1 | grep 'OpenBSD' >/dev/null
test -f browser/egress.py
if getent passwd atlas-route >/dev/null || test -e /var/lib/atlas-route || test -e /etc/systemd/system/atlas-route.socket; then
    echo "Refusing to replace an existing relay or account." >&2; exit 1
fi
test "$(wc -l < relay.pub)" -eq 1
ssh-keygen -lf relay.pub | grep '(ED25519)' >/dev/null
read -r kind key comment <relay.pub
[[ "$kind" == ssh-ed25519 && "$key" =~ ^[A-Za-z0-9+/=]+$ ]]
useradd --system --user-group --no-create-home --home-dir /var/lib/atlas-route --shell /bin/sh atlas-route
install -d -m 0755 /var/lib/atlas-route /var/lib/atlas-route/.ssh /usr/local/lib/atlas-route
# Root owns every component including the key file. The sole authorized key
# is restricted to one CONNECT stream, no shell, PTY, user RC or forwarding.
printf 'restrict,command="/usr/bin/nc -N -w 40 -U /run/atlas-route.sock" ssh-ed25519 %s\n' "$key" |
    install -m 0644 /dev/stdin /var/lib/atlas-route/.ssh/authorized_keys
install -m 0644 browser/egress.py /usr/local/lib/atlas-route/egress.py
install -m 0644 atlas-route.service atlas-route.socket /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now atlas-route.socket
test -S /run/atlas-route.sock
