#!/usr/bin/env bash
# Run from a verified bundle on a new Debian or Oracle Linux 9 host.
# --direct binds the VM's private NIC and accepts only one public IPv4 source.
# --check validates addresses and prospective credentials without host changes.
set -euo pipefail
umask 077
export LC_ALL=C PATH=/usr/sbin:/usr/bin:/sbin:/bin

fail() { printf 'MEN gateway: %s\n' "$*" >&2; exit 1; }
check=0
direct=0
while [[ ${1:-} == --* ]]; do
    case "$1" in
        --check) check=1 ;;
        --direct) direct=1 ;;
        *) fail "unknown option $1" ;;
    esac
    shift
done
[[ $# == 3 ]] || fail 'usage: bash install-gateway.sh [--check] [--direct] GATEWAY_DIR SERVER_BIND_IPV4 MAC_SOURCE_IPV4'
source_dir=${1%/}
server=$2
mac=$3

tail_ip() {
    [[ $1 != 100.100.100.100 && $1 != 100.115.9[23].* ]] &&
    [[ $1 =~ ^100\.([1-9][0-9]{1,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$ ]] &&
        (( BASH_REMATCH[1] >= 64 && BASH_REMATCH[1] <= 127 && BASH_REMATCH[2] <= 255 && BASH_REMATCH[3] <= 255 ))
}
direct_ip() {
    local octet='(0|[1-9][0-9]{0,2})'
    local pattern="^$octet\\.$octet\\.$octet\\.$octet$"
    [[ $1 =~ $pattern ]] || return 1
    local a=${BASH_REMATCH[1]} b=${BASH_REMATCH[2]} c=${BASH_REMATCH[3]} d=${BASH_REMATCH[4]}
    (( a <= 255 && b <= 255 && c <= 255 && d <= 255 )) || return 1
    if (( a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) )); then
        [[ $2 == private ]]
        return
    fi
    # Exclude special-use networks, including shared, documentation and test ranges.
    [[ $2 == public ]] && (( a > 0 && a < 224 && a != 127 &&
        !(a == 100 && b >= 64 && b <= 127) && !(a == 169 && b == 254) &&
        !(a == 192 && ((b == 0 && (c == 0 || c == 2)) || (b == 88 && c == 99))) &&
        !(a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) &&
        !(a == 203 && b == 0 && c == 113) ))
}
if (( direct )); then
    direct_ip "$server" private || fail 'expected the RFC1918 IPv4 address assigned to the VM'
    direct_ip "$mac" public || fail 'expected one public IPv4 address for the Mac connection'
else
    tail_ip "$server" && tail_ip "$mac" && [[ $mac != "$server" ]] ||
        fail 'expected two distinct Tailscale IPv4 addresses in 100.64.0.0/10'
fi

os=$(uname -s)
# Resolve the helper and unit from the verified bundle, never the caller's cwd.
[[ ! -L ${BASH_SOURCE[0]} ]] || fail 'use the installer in the verified bundle directly'
bundle=$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
crate=$bundle/atlas-men
bin=$crate/target/release/atlas-men
unit=$crate/atlas-men.service
for part in "$crate" "$crate/target" "$crate/target/release" "$bin" "$unit"; do
    [[ ! -L $part ]] || fail 'linked files or directories in gateway bundle'
done
metadata() {
    if [[ $os == Darwin ]]; then stat -f '%Lp %l %z' "$1"; else stat -c '%a %h %s' -- "$1"; fi
}
[[ $source_dir == /* ]] || source_dir=$PWD/$source_dir
[[ -d $source_dir && ! -L $source_dir && $(metadata "$source_dir") == '700 '* ]] ||
    fail 'expected a private gateway directory with mode 0700'
shopt -s nullglob dotglob
entries=("$source_dir"/*)
[[ ${#entries[@]} == 12 ]] || fail 'expected exactly twelve gateway files'

files=()
for lane in browser dot agent services; do
    for ext in key cert peer; do
        name=$lane.$ext
        path=$source_dir/$name
        [[ -f $path && ! -L $path ]] || fail "expected a regular $name"
        read -r mode links size <<< "$(metadata "$path")"
        [[ $mode == 600 && $links == 1 ]] && (( size > 0 && size <= 4096 )) ||
            fail "check permissions, links and size of $name"
        files+=("$name")
    done
    # The Mac-side directory has the opposite roles. Never upload or install it.
    cert=$source_dir/$lane.cert
    peer=$source_dir/$lane.peer
    [[ $(openssl x509 -inform DER -in "$cert" -noout -subject -nameopt RFC2253) == *CN=gateway.atlas.invalid &&
       $(openssl x509 -inform DER -in "$peer" -noout -subject -nameopt RFC2253) == *CN=client.atlas.invalid ]] ||
        fail "wrong certificate roles for $lane"
    # Standalone Linux --check without a build can still use OpenSSL.
    # Some versions cannot read the PKCS#8 format used by the Rust helper.
    if [[ $os == Linux && ! -x $bin ]]; then
        public=$(openssl x509 -inform DER -in "$cert" -noout -pubkey) || fail "invalid $lane certificate"
        key=$(openssl pkey -inform DER -in "$source_dir/$lane.key" -passin pass: -pubout) || fail "invalid $lane key"
        [[ -n $public && $key == "$public" ]] || fail "unmatched $lane key"
    fi
done
if [[ $os == Linux && -x $bin ]]; then
    [[ -f $bin && ! -L $bin ]] || fail 'expected a regular gateway binary'
    "$bin" check-gateway --dir "$source_dir" || fail 'gateway TLS configuration failed'
fi
if (( check )); then
    echo 'Gateway files, certificate roles and address syntax checked. No host or network changes.'
    exit 0
fi

[[ $os == Linux && -f /etc/os-release && $EUID == 0 ]] || fail 'installation requires root on Linux'
distro=$(. /etc/os-release; printf '%s:%s' "$ID" "${VERSION_ID%%.*}")
case "$distro" in
    debian:*|ol:9) ;;
    *) fail 'supported systems are Debian and Oracle Linux 9' ;;
esac
for cmd in systemctl nft ss ip install awk cmp; do
    command -v "$cmd" >/dev/null || fail "missing command $cmd"
done
# LoadCredential and the %d credential directory require systemd 247 or later.
version=$(systemctl --version | awk 'NR==1 {print $2}')
[[ $version =~ ^[0-9]+$ ]] && (( version >= 247 )) || fail 'systemd 247 or newer is required'
if [[ $distro == ol:9 ]]; then
    command -v restorecon >/dev/null || fail 'install policycoreutils for SELinux file labels'
fi
[[ -f $bin && -x $bin && ! -L $bin && -f $unit && ! -L $unit ]] || fail 'missing release binary or unit in bundle'
zone=
if (( direct )); then
    device=$(ip -4 -o address show up scope global | awk -v addr="$server" '
        $3=="inet" {split($4, part, "/"); if (part[1] == addr) print $2}')
    # Multiple matches contain a newline. Reject them and virtual tunnel devices.
    [[ $device =~ ^[a-zA-Z0-9_.-]{1,15}$ && -e /sys/class/net/$device/device &&
       $(<"/sys/class/net/$device/type") == 1 ]] ||
        fail 'bind address must belong to a single active Ethernet NIC'
    if systemctl is-active --quiet firewalld.service; then
        command -v firewall-cmd >/dev/null || fail 'missing firewall-cmd'
        zone=$(firewall-cmd --get-zone-of-interface="$device") ||
            [[ $zone == 'no zone' ]] || fail 'cannot determine the firewalld zone'
        if [[ $zone == 'no zone' ]]; then zone=$(firewall-cmd --get-default-zone); fi
        [[ $zone =~ ^[a-zA-Z0-9_.-]+$ ]] || fail 'invalid firewalld zone'
        rich="rule family=\"ipv4\" source address=\"$mac/32\" destination address=\"$server/32\" port port=\"48520-48523\" protocol=\"udp\" accept"
    fi
else
    device=tailscale0
    systemctl is-active --quiet tailscaled.service || fail 'start and connect Tailscale first'
    ip -4 -o address show dev tailscale0 | awk -v addr="$server" '
        {split($4, part, "/"); if (part[1] == addr) found=1} END {exit !found}' ||
        fail 'server address is not assigned to tailscale0'
fi

conf=/etc/atlas-men
target=/usr/local/bin/atlas-men
service=/etc/systemd/system/atlas-men.service
for path in "$conf" "$target" "$service" "$service.d"; do
    [[ ! -e $path && ! -L $path ]] || fail "existing $path, refusing to overwrite"
done
[[ $(systemctl show -p LoadState --value atlas-men.service) == not-found ]] || fail 'unit already installed'
sockets=$(ss -Hlun 'sport >= :48520 and sport <= :48523')
[[ -z $sockets ]] || fail 'gateway UDP port already in use'
tables=$(nft list tables)
if grep -Fxq 'table inet atlas_men' <<< "$tables"; then fail 'firewall table already exists'; fi

# One atomic transaction, scoped to our table and the gateway's four sockets.
# An external flush of the host firewall requires restarting atlas-men. Restrict
# access independently in OCI ingress rules or the Tailscale policy.
rules=$(cat <<EOF
add table inet atlas_men
delete table inet atlas_men
table inet atlas_men {
    chain input {
        type filter hook input priority -10; policy accept;
        ip daddr $server udp dport 48520-48523 iifname != "$device" drop
        ip daddr $server udp dport 48520-48523 ip saddr != $mac drop
    }
}
EOF
)
nft --check --file - <<< "$rules" || fail 'cannot apply gateway input rules'

# The private nft table restricts the source and interface even if the VM's
# existing firewall has broader accepts. Open only this tuple in firewalld.
added_runtime=0
added_permanent=0
ensure_rule() {
    local flag=$1 result
    shift
    if firewall-cmd "$@" --zone="$zone" --query-rich-rule="$rich" >/dev/null; then
        return 0
    else
        [[ $? == 1 ]] || fail 'cannot query the firewalld rule'
    fi
    result=$(firewall-cmd "$@" --zone="$zone" --add-rich-rule="$rich" 2>&1) ||
        fail "cannot add firewalld rule: $result"
    # firewall-cmd returns success even for ALREADY_ENABLED.
    if [[ $result != *ALREADY_ENABLED* ]]; then printf -v "$flag" 1; fi
    firewall-cmd "$@" --zone="$zone" --query-rich-rule="$rich" >/dev/null ||
        fail 'firewalld did not retain the gateway rule'
}

mkdir -m 0700 "$conf"
started=0
on_exit() {
    if (( $? != 0 )); then
        if (( added_runtime )); then
            firewall-cmd --zone="$zone" --remove-rich-rule="$rich" ||
                echo 'Check runtime firewalld cleanup.' >&2
        fi
        if (( added_permanent )); then
            firewall-cmd --permanent --zone="$zone" --remove-rich-rule="$rich" ||
                echo 'Check permanent firewalld cleanup.' >&2
        fi
        if (( started )) && systemctl stop atlas-men.service && (( direct )); then
            if nft list table inet atlas_men >/dev/null 2>&1; then
                nft delete table inet atlas_men || echo 'Check nft table cleanup.' >&2
            fi
        fi
        echo 'Setup incomplete. Inspect the new files under /etc/atlas-men before retrying.' >&2
    fi
}
trap on_exit EXIT
trap 'exit 1' HUP INT TERM
for name in "${files[@]}"; do
    install -m 0600 "$source_dir/$name" "$conf/$name"
    cmp -s "$source_dir/$name" "$conf/$name" || fail "copy failed for $name"
done
printf 'MEN_ADDRESS=%s\nMEN_PORT=48520\n' "$server" > "$conf/gateway.conf"
printf '%s\n' "$rules" > "$conf/input.nft"
install -m 0755 "$bin" "$target"
mkdir -m 0755 "$service.d"
# Run only nft with host privileges, before the existing daemon binds sockets.
dependencies=nftables.service
dropin=$service.d/direct.conf
if (( !direct )); then
    dependencies="tailscaled.service $dependencies"
    dropin=$service.d/tailnet.conf
fi
{
    echo '[Unit]'
    if (( !direct )); then echo 'Wants=tailscaled.service'; fi
    echo "After=$dependencies firewalld.service"
    echo "PartOf=$dependencies"
    cat <<'EOF'

[Service]
ExecStartPre=+/usr/sbin/nft --file /etc/atlas-men/input.nft
EOF
} > "$dropin"
install -m 0644 "$unit" "$service"
if [[ $distro == ol:9 ]]; then
    restorecon -R "$conf" "$target" "$service" "$service.d"
fi
systemctl daemon-reload
started=1
systemctl start atlas-men.service
for attempt in {1..20}; do
    pid=$(systemctl show -p MainPID --value atlas-men.service)
    if [[ $pid != 0 ]] && ss -H4lunp | awk -v addr="$server" -v pid="$pid" '
        index($0, "pid=" pid ",") {bound[$4]=1}
        END {for (p=48520; p<=48523; p++) if (!(addr ":" p in bound)) exit 1}'; then
        nft list chain inet atlas_men input >/dev/null
        if [[ -n $zone ]]; then
            ensure_rule added_runtime
            ensure_rule added_permanent --permanent
        fi
        systemctl is-active --quiet atlas-men.service
        systemctl enable atlas-men.service
        echo 'Gateway listening on all four private ports. Verify each lane from the Mac.'
        exit 0
    fi
    sleep 0.5
done
fail 'gateway did not bind all four private UDP sockets'
