#!/usr/bin/env bash
# Install on the LAN gateway after building and testing both release binaries.
# Takes the built atlas-men and atlas-status crate directories, in that order.
set -euo pipefail
umask 077
[[ $(id -u) == 0 && $# == 2 ]] || { echo 'Run as root with the atlas-men and atlas-status build directories.' >&2; exit 2; }
men=$1/target/release/atlas-men
src=$2
bin=/usr/local/bin
units=/etc/systemd/system
drop=$units/atlas-men.service.d
[[ -x $men && -x $src/target/release/atlas-status && -f /etc/atlas-accounts/data-services.json ]]
systemctl is-active --quiet atlas-men.service
[[ -f $bin/atlas-men && ! -L $bin/atlas-men ]]
for file in "$bin/atlas-status" "$units/atlas-status.socket" "$units/atlas-status@.service" "$drop/30-status.conf" /run/atlas-status.sock; do
    [[ ! -e $file && ! -L $file ]] || { echo "Refusing to replace $file" >&2; exit 1; }
done
if getent group atlas-status >/dev/null; then echo 'Group already in use' >&2; exit 1; fi
backup=$(mktemp -d /root/atlas-status-backup.XXXXXXXX)
cp -p "$bin/atlas-men" "$backup/atlas-men"
echo "Previous gateway preserved in $backup"
groupadd --system atlas-status
rollback() {
    set +e
    systemctl disable --now atlas-status.socket
    rm -f "$drop/30-status.conf" "$units/atlas-status.socket" "$units/atlas-status@.service" "$bin/atlas-status"
    cp -p "$backup/atlas-men" "$bin/atlas-men.restore.$$"
    mv -f "$bin/atlas-men.restore.$$" "$bin/atlas-men"
    systemctl daemon-reload
    systemctl restart atlas-men.service
    groupdel atlas-status
}
trap rollback ERR
install -d -m 0755 "$drop"
install -m 0644 "$src/men-status.conf" "$drop/30-status.conf"
install -m 0644 "$src/atlas-status.socket" "$src/atlas-status@.service" "$units/"
install -m 0755 "$src/target/release/atlas-status" "$bin/atlas-status"
install -m 0755 "$men" "$bin/atlas-men.new.$$"
mv -f "$bin/atlas-men.new.$$" "$bin/atlas-men"
systemd-analyze verify "$units/atlas-status.socket" "$units/atlas-status@.service" "$units/atlas-men.service"
systemctl daemon-reload
systemctl enable --now atlas-status.socket
python3 - <<'PY'
import json, socket
with socket.socket(socket.AF_UNIX) as sock:
    sock.settimeout(2)
    sock.connect('/run/atlas-status.sock')
    result = json.loads(sock.makefile('rb').read(257))
    assert set(result) == {'redis_ms', 'db_ms'}
    assert all(x is None or (type(x) in (float,int) and 0 <= x <= 1500) for x in result.values())
    print("Status worker replied.")
PY
systemctl restart atlas-men.service
sleep 1
systemctl is-active --quiet atlas-men.service
pid=$(systemctl show -p MainPID --value atlas-men.service)
[[ $(ss -H4ulnp 'sport >= :48520 and sport <= :48523' | grep -Fc "pid=$pid,") == 4 ]]
trap - ERR
echo 'Local status checks enabled for the paired gateway.'
