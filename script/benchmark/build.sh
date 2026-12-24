#!/bin/bash
# Exercise the normal XPC architecture with a disposable website store.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
work="$PWD/.private/bench"
mkdir -p "$work"
./script/setup_chromium.sh
./script/atlas_swift.sh build -c release --product Atlas -j 4
# Never start the daily app to benchmark a temporary profile.
sed 's/keyStore: any VaultKeyStoring = DefaultKeyStore()/keyStore: any VaultKeyStoring = MemoryVaultKeyStore()/' Sources/Atlas/Security/EncryptedVault.swift > "$work/EncryptedVault.swift"
grep -q 'keyStore: any VaultKeyStoring = MemoryVaultKeyStore()' "$work/EncryptedVault.swift"
cat >"$work/main.swift" <<'SWIFT'
import AppKit
import ChromiumBridge
precondition(Bundle.main.bundleIdentifier == "test.local.atlas.benchmark")
precondition(EncryptedVault.defaultDirectory.path.contains("/.private/bench/pair-Atlas-"))
precondition(Bundle.main.object(forInfoDictionaryKey: "AtlasTestRun") is String)
_ = NCApplication.shared
AtlasApp.main()
SWIFT
files=()
while IFS= read -r file; do files+=("$file"); done < <(find Sources/Atlas -name '*.swift' ! -name main.swift ! -name EncryptedVault.swift | sort)
swiftc -O script/benchmark/launch.swift -o "$work/launch"
swiftc -DATLAS_BENCHMARK -DATLAS_RUST_SEARCH -I Rust/atlas-search/include -DATLAS_RUST_DOT -I Rust/atlas-core/include .build/rust/release/libatlas_core.a \
  -swift-version 5 -target arm64-apple-macosx14.0 -module-name Atlas -whole-module-optimization -O -num-threads 4 \
  -I .build/release .build/release/{CSystem,SystemPackage,Logging,EventSource,MCP}.o \
  -I Sources/ChromiumBridge/include -F .build/release -lc++ -framework AppKit -framework Sparkle -lsqlite3 \
  -framework Metal -framework IOSurface -framework CoreVideo -framework QuartzCore -framework Security -framework UniformTypeIdentifiers \
  -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' .build/release/ChromiumBridge.o \
  "${files[@]}" "$work/EncryptedVault.swift" "$work/main.swift" -o "$work/Atlas"
PYTHONPATH=script/isolated python3 -B - "$work" <<'PY'
import build, install, sys, tempfile
from pathlib import Path
work = Path(sys.argv[1])
destination = work / 'Benchmark Atlas.app'
build.compile_host(work, 'test')
with tempfile.TemporaryDirectory(dir=work) as stage:
    app = Path(stage) / destination.name
    build.stage(work, app, 'benchmark')
    if destination.exists():
        if (destination.is_symlink() or install.metadata(destination)['CFBundleIdentifier'] != build.BENCHMARK_ID
                or install.running(destination)):
            raise SystemExit('Refusing to replace an active or unexpected benchmark app.')
        install.swap(destination, app)
    else:
        app.rename(destination)
PY
