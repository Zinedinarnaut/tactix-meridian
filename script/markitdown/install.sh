#!/bin/bash
# Install the optional Office reader for this user. Never run from the picker.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
root="$HOME/.local/share/atlas/markitdown"
uv="$(command -v uv || true)"
if [[ ! -x "$uv" ]]; then
    echo "Install uv first, then rerun script/markitdown/install.sh." >&2
    exit 1
fi
mkdir -p "$root"
export UV_PYTHON_INSTALL_DIR="$root/python"
"$uv" python install 3.12.16 --no-bin
python=$("$uv" python find --managed-python --no-project 3.12.16)
"$uv" venv --allow-existing --no-project --python "$python" "$root/venv"
"$uv" pip sync --python "$root/venv/bin/python" --no-build --require-hashes requirements.lock
install -m 600 convert.py "$root/convert.py"
