#!/usr/bin/env bash
# Use the same locked Rust core for Mac builds and tests.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in build|test|--rust-only) ;; *) echo "Usage: $0 build|test|--rust-only [SwiftPM options]" >&2; exit 2 ;; esac
if ! command -v cargo >/dev/null && [[ -x "$HOME/.cargo/bin/cargo" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi
MACOSX_DEPLOYMENT_TARGET=14.0 cargo build --locked --offline --release \
    --manifest-path Rust/atlas-core/Cargo.toml --target-dir "$PWD/.build/rust"
if [[ "$1" == --rust-only ]]; then exit 0; fi
# SwiftPM does not track the contents of an external -Xlinker input. Give
# each Rust revision a distinct link command without copying the archive.
archive="$PWD/.build/rust/release/libatlas_core.a"
digest="$(shasum -a 256 "$archive" | cut -d' ' -f1)"
link="$PWD/.build/rust/core-$digest.a"
if [[ ! -L "$link" ]]; then ln -s "release/libatlas_core.a" "$link"; fi
exec ./script/macos_swift.sh "$@" -Xswiftc -DATLAS_RUST_DOT -Xswiftc -I -Xswiftc "$PWD/Rust/atlas-core/include" \
    -Xswiftc -DATLAS_RUST_SEARCH -Xswiftc -I -Xswiftc "$PWD/Rust/atlas-search/include" \
    -Xlinker "$link"
