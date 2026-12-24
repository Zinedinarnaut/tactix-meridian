#!/bin/bash
set -euo pipefail
# The disposable GUI fixture links the same Swift and Rust sources as Meridian.
# Its only Objective-C++ objects are the XPC proxy and its presentation views.
cd "$(dirname "$0")/../.."
out="$1"
build="$2"
# Build the locked Rust archive and the SDK modules used by this manual link.
./script/atlas_swift.sh build --target MCP -c release -j 4
files=()
while IFS= read -r file; do files+=("$file"); done < <(find Sources/Atlas -name '*.swift' | sort)
files+=(script/isolated/FullSmoke.swift)
flags=(-Onone -j 4 -D ATLAS_ISOLATION_TEST)
sdk="$(xcrun --sdk macosx --show-sdk-path)"
flags+=(-sdk "$sdk" -Xclang-linker -isysroot -Xclang-linker "$sdk")
swiftc -DATLAS_RUST_SEARCH -I Rust/atlas-search/include -DATLAS_RUST_DOT -I Rust/atlas-core/include .build/rust/release/libatlas_core.a \
  -swift-version 5 -target arm64-apple-macosx14.0 -module-name Atlas "${flags[@]}" \
  -I .build/release .build/release/{CSystem,SystemPackage,Logging,EventSource,MCP}.o \
  -I Sources/ChromiumBridge/include -F .build/release -lc++ -framework AppKit -framework Sparkle \
  -framework Metal -framework IOSurface -framework CoreVideo -framework QuartzCore -framework Security -framework UniformTypeIdentifiers \
  -lsqlite3 -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
  "$build"/{Client,Presentation,Session,Prompts}.o "${files[@]}" -o "$out"
