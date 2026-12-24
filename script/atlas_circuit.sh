#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
if ! command -v cargo >/dev/null && [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi
case "$*" in
    ""|--test|--browser|--demo|--serve) ;;
    *) echo "Usage: $0 [--test | --browser | --demo | --serve]" >&2; exit 2 ;;
esac
crate="$PWD/Rust/atlas-circuit"
export ATLAS_CIRCUIT_BIN="$crate/target/debug/atlas-circuit"
common=(--manifest-path "$crate/Cargo.toml" --locked --target-dir "$crate/target" -j 4)
cargo build "${common[@]}"
case "$*" in
    --demo) exec python3 -B script/circuit/dashboard.py --open ;;
    --serve) exec python3 -B script/circuit/dashboard.py ;;
    --browser) exec python3 -B script/circuit/check_browser.py ;;
    ""|--test)
        cargo test --offline "${common[@]}"
        exec python3 -B -m unittest discover -v -s script/circuit
        ;;
esac
