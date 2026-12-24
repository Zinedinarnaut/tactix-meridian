#!/bin/bash
# Execute on the Pi after testing the private worker. Retain an encrypted state copy.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
source_binary=${1:-../target/release/atlas-dot}
binary=/usr/local/bin/atlas-dot
dropin=/etc/systemd/system/atlas-dot.service.d/agent.conf
state=/var/lib/atlas-dot
test "$(id -u)" = 0
test -x "$source_binary"
test -f "$binary"
test -d "$state"
test ! -e "$dropin"
test -S /run/atlas-dot-agent.sock
systemctl is-active --quiet atlas-dot.service
systemctl is-active --quiet atlas-dot-agent.service
healthy() {
    curl --max-time 3 -fsS http://127.0.0.1:8793/health | grep -q '"status":"ok"'
}
idle() {
    local pid temp active
    pid=$(systemctl show -p MainPID --value atlas-dot-browser.service)
    test "$pid" -gt 1
    temp=/proc/$pid/root/tmp
    active=$(find "$temp" -mindepth 1 -maxdepth 1 -type d \( -name 'dot-screen-*' -o -name 'atlas-dot-*' \) -print -quit)
    test -z "$active"
    local sockets
    sockets=$(ss -xHnp)
    if grep -q '/run/atlas-dot-browser.sock' <<<"$sockets"; then
        echo 'A remote browser is still in use.' >&2
        return 1
    fi
}
healthy
idle
mkdir -p /var/backups
backup=$(mktemp -d /var/backups/atlas-dot-agent.XXXXXXXX)
cp -a "$binary" "$backup/atlas-dot"
cmp "$binary" "$backup/atlas-dot"
cp -a "$state"/. "$backup/state"
diff -qr "$state"/. "$backup/state" >/dev/null
echo "Verified private backup in $backup"
staged=$(mktemp /usr/local/bin/.atlas-dot.XXXXXX)
trap 'rm -f -- "$staged"' EXIT
install -m755 "$source_binary" "$staged"
cmp "$source_binary" "$staged"
idle
rollback() {
    trap - ERR
    echo 'Restoring previous Dot API.' >&2
    rm -f -- "$dropin"
    install -m755 "$backup/atlas-dot" "$staged"
    mv -T "$staged" "$binary"
    systemctl daemon-reload
    systemctl restart atlas-dot.service
    exit 1
}
trap rollback ERR
install -Dm644 agent.conf "$dropin"
systemctl daemon-reload
mv -T "$staged" "$binary"
systemctl restart atlas-dot.service
for i in {1..20}; do
    if healthy 2>/dev/null; then break; fi
    sleep 0.5
done
healthy
systemctl show atlas-dot -p SupplementaryGroups --value | grep -qw atlas-noca-client
test "$(curl --max-time 4 -sS -o /dev/null -w '%{http_code}' -X POST http://127.0.0.1:8793/v1/browser/dot/agent)" = 401
trap - ERR
echo 'Dot API healthy and rejects unauthenticated starts.'
