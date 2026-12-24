#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
base=/opt/atlas-noca
test -e "$base/terminal-root/runtime/terminal.py"
install -m644 terminal.py "$base/terminal-root/runtime/"
install -m644 planner.py broker.py "$base/"
install -m644 atlas-noca-terminal@.service atlas-dot-agent.service atlas-dot-agent.socket /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now atlas-dot-agent.socket
systemctl start atlas-dot-agent.service
