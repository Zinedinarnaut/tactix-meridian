#!/bin/bash
# Isolate the two release decoders with synthetic data. Never open a profile.
set -euo pipefail
cd "$(dirname "$0")/../.."
./script/atlas_swift.sh --rust-only
work="$(mktemp -d "${TMPDIR:-/tmp}/atlas-dot-stream.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT

# The Swift fallback shares a file with the iOS URLSession client. Compile only
# its real declaration and its error type, without the network or UI targets.
{
    echo 'import Foundation'
    sed -n '/^enum AssistantError: LocalizedError {/,/^}/p' Sources/Atlas/Assistant/AssistantModels.swift
    sed -n '/^struct SwiftChatStream {/,/^}/p' Sources/Atlas/Assistant/GroqAssistantClient.swift
} > "$work/Reference.swift"
cp script/benchmark/DotStream.swift "$work/main.swift"
swiftc -O -whole-module-optimization -swift-version 5 -DATLAS_RUST_DOT \
    -I Rust/atlas-core/include .build/rust/release/libatlas_core.a \
    "$work/Reference.swift" Sources/Atlas/Dot/DotCloudStream.swift "$work/main.swift" -o "$work/decode"
"$work/decode"
