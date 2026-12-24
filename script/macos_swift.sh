#!/usr/bin/env bash
# Run SwiftPM for either Mac package with the selected SDK at link time.
set -euo pipefail
sdk="$(xcrun --sdk macosx --show-sdk-path)"
# With Xcode 27, Swift Build supplies -sdk to swiftc but the underlying
# clang link can record the deployment target as the SDK. Forward the root
# explicitly so AppKit sees the SDK we built against. Keep the minimum OS
# in each Package.swift (14 for Atlas, 15 for the optional reply renderer).
exec xcrun --sdk macosx swift "$@" --sdk "$sdk" \
    -Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$sdk"
