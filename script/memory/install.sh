#!/bin/bash
# User-local dependencies only. Never initialize, open or reset any profile/database.
set -euo pipefail
umask 077
if [[ $# -gt 1 || (${1:-} != "" && ${1:-} != "--python-only") ]]; then
    echo "Usage: script/memory/install.sh [--python-only]" >&2
    exit 2
fi
cd "$(dirname "$0")"
root="$HOME/.local/share/atlas/dot-memory-45"
uv="$(command -v uv || true)"
if [[ ! -x "$uv" ]]; then
    echo "Install uv first, then rerun script/memory/install.sh." >&2
    exit 1
fi
mkdir -p "$root"
export UV_PYTHON_INSTALL_DIR="$root/python"
"$uv" python install 3.12.16 --no-bin
python=$("$uv" python find --managed-python --no-project 3.12.16)
# Refresh the interpreter link even on a development install previously
# pointing into a checkout. Retain installed files until sync verifies pins.
"$uv" venv --allow-existing --no-project --python "$python" "$root/venv"
"$uv" pip sync --python "$root/venv/bin/python" --no-build --require-hashes requirements.lock
"$root/venv/bin/python" -IB -c '
import pathlib, sys
root = pathlib.Path(sys.argv[1]).resolve()
assert pathlib.Path(sys.base_prefix).resolve().is_relative_to(root / "python")
assert sys.version_info[:3] == (3, 12, 16)
' "$root"
if [[ ${1:-} == "--python-only" ]]; then
    exit 0
fi

pg="$root/pgsql"
if [[ -d "$pg" ]]; then
    if [[ $("$pg/bin/pg_config" --version) == "PostgreSQL 17.12" && -f "$pg/lib/vector.dylib" ]] &&
       grep -Fq "default_version = '0.8.7'" "$pg/share/extension/vector.control"; then
        echo "PostgreSQL 17.12 with pgvector 0.8.7 already installed."
        exit 0
    fi
    echo "An incomplete or different PostgreSQL installation already exists under $pg. Left unchanged." >&2
    exit 1
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/atlas-memory.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cd "$work"
archive=postgresql-17.12.tar.bz2
curl --fail --show-error --location --proto '=https' --proto-redir '=https' \
    "https://ftp.postgresql.org/pub/source/v17.12/$archive" --output "$archive"
echo "9cf136a703d8ee2f83465c43be4e9e8e7930c82b0bfba13be7e2537be769ac55  $archive" | shasum -a 256 -c -
git clone --depth 1 --branch v0.8.7 https://github.com/pgvector/pgvector.git vector
if [[ $(git -C vector rev-parse HEAD) != f37c13f68b57d2c3472b2214fbcff699d6d34876 ]]; then
    echo "Unexpected pgvector revision." >&2
    exit 1
fi
tar -xjf "$archive"
(
    cd postgresql-17.12
    ./configure --prefix="$pg" --without-icu --without-readline --disable-debug
    make -j 5
    make install
)
make -C vector PG_CONFIG="$pg/bin/pg_config" OPTFLAGS='' install
