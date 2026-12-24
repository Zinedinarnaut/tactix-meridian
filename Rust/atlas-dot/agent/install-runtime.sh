#!/bin/bash
# Run with the staged agent directory, pinned source and frozen ARM64 venv.
set -euo pipefail
cd "$(dirname "$0")"
base=/opt/atlas-noca
root=$base/terminal-root
src=../vendor
test "$(id -u)" = 0
test -s /etc/atlas-dot/groq.cred
test ! -e "$base"
test "$(/usr/bin/python3 -I -c 'import sys;print(sys.version_info[:2])')" = '(3, 12)'
for group in atlas-noca-link atlas-noca-client; do
    getent group "$group" >/dev/null || groupadd --system "$group"
done
install -dm755 "$base" "$base/controllers" "$root"/{usr/bin,usr/lib,tmp,work,dev,proc,sys,run,packages,runtime}
ln -s usr/bin "$root/bin"
ln -s usr/lib "$root/lib"
cp -a "$src/agent/.venv" "$base/venv"
cp -a "$src/agent/src/noca_agent" "$base/"
cp -a "$src/agent/"{LICENSE,NOTICE,THIRD_PARTY_NOTICES.md,uv.lock,pyproject.toml} "$base/"
cp -a "$src/controllers/"{LICENSE,NOTICE,THIRD_PARTY_NOTICES.md} "$base/controllers/"
cp -a "$src/controllers/"{terminal_controller,service_child_env.py,service_child_env.py.license} "$root/runtime/"
install -m644 terminal.py "$root/runtime"
packages="$base/venv/lib/python3.12/site-packages"
cp -a "$packages"/{annotated_types,pydantic,pydantic_core,typing_inspection,typing_extensions.py} "$root/packages/"
chown -R root:root "$base"
chmod -R u=rwX,go=rX "$base"
/usr/bin/python3 -I -m compileall -q "$packages" "$base/noca_agent" "$root/runtime" "$root/packages"
install -m644 atlas-noca-terminal.socket atlas-noca-terminal@.service /etc/systemd/system/
systemctl daemon-reload
systemctl start atlas-noca-terminal.socket
systemctl is-active atlas-noca-terminal.socket
