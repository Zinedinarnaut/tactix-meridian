#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/atlas-playback.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -O Sources/Atlas/Profile/{ProfileAvatarImage,MetalAvatarFrames,ProfileAvatarPlaybackView}.swift \
    script/benchmark/AvatarPlaybackCheck.swift -o "$work/playback"
for enabled in YES NO; do
    results=$("$work/playback" -Atlas.hardwareAcceleration "$enabled")
    printf '%s\n' "$results"
    grep -q '^PASS native avatar playback$' <<<"$results"
done
if [[ "${1:-}" == "--measure" ]]; then
    swiftc -O Sources/Atlas/Profile/{ProfileAvatarImage,MetalAvatarFrames,ProfileAvatarPlaybackView}.swift \
        script/benchmark/AvatarPlaybackLoad.swift -o "$work/load"
    "$work/load" -Atlas.hardwareAcceleration YES
fi
