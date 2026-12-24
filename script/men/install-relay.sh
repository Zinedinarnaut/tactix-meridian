#!/usr/bin/env bash
# From the verified source bundle on the Pi, after its offline release build.
set -euo pipefail
umask 077
[[ $# == 3 ]] || { echo 'Usage: install-relay.sh PI_LAN_IP MAC_LAN_IP PUBLIC_EXIT_IP' >&2; exit 2; }
[[ $(id -u) == 0 ]] || { echo 'Run as root on the relay.' >&2; exit 1; }
entry=$1 client=$2 exit_ip=$3
python3 - "$entry" "$client" "$exit_ip" <<'PY'
import ipaddress, sys
entry, client, target = map(ipaddress.IPv4Address, sys.argv[1:])
private = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]
if entry == client or not all(any(a in n for n in private) for a in (entry, client)):
    raise SystemExit("Expected two different private LAN addresses")
if not target.is_global or target.is_multicast:
    raise SystemExit("Expected a public IPv4 exit")
PY
ip -o -4 address show | awk '{split($4,a,"/");print a[1]}' | grep -Fxq "$entry"
[[ -z "$(ss -H4uln 'sport >= :48524 and sport <= :48527')" ]] || { echo 'Relay ports occupied.' >&2; exit 1; }
bin=/usr/local/bin/atlas-men-relay
etc=/etc/atlas-men-relay
unit=/etc/systemd/system/atlas-men-relay.service
for path in "$bin" "$etc" "$unit" "$unit.d"; do
    [[ ! -e "$path" && ! -L "$path" ]] || { echo "Refusing to replace $path" >&2; exit 1; }
done
[[ -f atlas-men/atlas-men-relay.service && -x atlas-men/target/release/atlas-men ]]
rollback() {
    set +e
    systemctl disable --now atlas-men-relay.service
    rm -f "$bin" "$unit" "$unit.d/addresses.conf" "$etc/relay.conf"
    rmdir "$unit.d" "$etc"
    systemctl daemon-reload
}
trap rollback ERR
install -d -m 0700 "$etc"
install -d -m 0755 "$unit.d"
printf 'MEN_ADDRESS=%s\nMEN_CLIENT=%s\nMEN_EXIT=%s\n' "$entry" "$client" "$exit_ip" >"$etc/relay.conf"
printf '[Service]\nIPAddressAllow=%s/32 %s/32\n' "$client" "$exit_ip" >"$unit.d/addresses.conf"
install -m 0755 atlas-men/target/release/atlas-men "$bin"
install -m 0644 atlas-men/atlas-men-relay.service "$unit"
systemd-analyze verify "$unit"
systemctl daemon-reload
systemctl start atlas-men-relay.service
sleep 1
systemctl is-active --quiet atlas-men-relay.service
pid=$(systemctl show -p MainPID --value atlas-men-relay.service)
[[ $(ss -H4ulnp 'sport >= :48524 and sport <= :48527' | grep -Fc "pid=$pid,") == 4 ]]
trap - ERR
echo "Relay started. Enable at boot only after testing the staged client."
