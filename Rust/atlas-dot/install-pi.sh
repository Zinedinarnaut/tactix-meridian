#!/bin/bash
# First installation on the Atlas Pi. Keep the current accounts service intact.
# Usage: ./install-pi.sh <existing Meridian username> <Funnel hostname>
set -euo pipefail
umask 077
cd "$(dirname "$0")"
[[ $# == 2 && $1 =~ ^[a-zA-Z0-9_.-]{3,64}$ && $2 =~ ^[a-zA-Z0-9.-]+$ ]] || { echo 'Supply the existing Meridian username and Funnel hostname.' >&2; exit 2; }
for destination in /etc/atlas-dot.conf /usr/local/bin/atlas-dot /etc/systemd/system/atlas-dot.service; do
    if sudo test -e "$destination" || sudo test -L "$destination"; then
        echo 'An existing Dot installation was preserved.' >&2
        exit 1
    fi
done
test -x target/release/atlas-dot
owner=$(sudo -u postgres psql -XqtA -v ON_ERROR_STOP=1 -d atlas_accounts -c \
    "SELECT encode(sha256(convert_to(id,'UTF8')), 'hex') FROM auth.users WHERE username='$1' AND NOT disabled AND 'browser:session'=ANY(scopes)")
[[ $owner =~ ^[a-f0-9]{64}$ ]] || { echo 'No unique active browser account.' >&2; exit 1; }
printf 'ATLAS_ACCOUNT_HOST=%s\nATLAS_DOT_OWNERS=%s\n' "$2" "$owner" | sudo install -m 0600 /dev/stdin /etc/atlas-dot.conf
unset owner
sudo install -m 0755 target/release/atlas-dot /usr/local/bin/atlas-dot
sudo install -m 0644 atlas-dot.service /etc/systemd/system/atlas-dot.service
sudo systemctl daemon-reload
sudo systemctl enable --now atlas-dot.service
for attempt in {1..12}; do
    if curl -fs --max-time 2 -o /dev/null http://127.0.0.1:8793/health; then
        test "$(curl -sS -o /dev/null --max-time 3 -w '%{http_code}' -H "Host: $2" http://127.0.0.1:8793/state)" = 401
        echo 'Dot is running on loopback. Route just /v1/browser/dot/ to port 8793.'
        exit 0
    fi
    sleep 1
done
echo 'Dot did not become healthy. Inspect the service before publishing a route.' >&2
exit 1
