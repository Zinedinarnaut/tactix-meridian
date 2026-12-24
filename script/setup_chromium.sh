#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CEF_CACHE="$ROOT/.cef"
CEF_VERSION='156.0.30+g6028375+chromium-156.0.8078.96'
CEF_FOLDER="cef_binary_${CEF_VERSION}_macosarm64_minimal"
# SHA-256 of the exact archive, cross-checked against the official release-index
# SHA-1 (6393d8a838d3b29f6b6939b970b5931dde2082aa) when this release was pinned.
CEF_SHA256='731b599e78c71bf33530d65bfa18963f7d1d59902c1f381f5452188e5116b855'
if [[ "$(uname -m)" != arm64 ]]; then
  echo 'This pinned Chromium runtime targets Apple silicon (arm64).' >&2
  exit 1
fi
mkdir -p "$CEF_CACHE/downloads"
ARCHIVE="$CEF_CACHE/downloads/cef.tar.bz2"
if ! python3 "$ROOT/script/cef_archive.py" verify "$ARCHIVE" "$CEF_SHA256" >/dev/null 2>&1; then
  # A partial network response can never replace the last verified archive.
  PENDING_ARCHIVE="$(mktemp "$CEF_CACHE/downloads/.cef-download.XXXXXX")"
  trap 'rm -f "$PENDING_ARCHIVE"' EXIT
  echo 'Downloading the pinned public Chromium Embedded Framework runtime (135 MB)…'
  curl --proto '=https' --proto-redir '=https' --fail --location --retry 3 \
    --connect-timeout 15 --max-time 600 \
    "https://cef-builds.spotifycdn.com/${CEF_FOLDER//+/%2B}.tar.bz2" --output "$PENDING_ARCHIVE"
  python3 "$ROOT/script/cef_archive.py" verify "$PENDING_ARCHIVE" "$CEF_SHA256"
  mv -f "$PENDING_ARCHIVE" "$ARCHIVE"
  trap - EXIT
fi
python3 "$ROOT/script/cef_archive.py" install "$ARCHIVE" "$CEF_CACHE" "$CEF_FOLDER" "$CEF_SHA256"
ln -sfn "$CEF_FOLDER" "$CEF_CACHE/current"
CEF_STATIC="$CEF_CACHE/build/libcef_dll_wrapper/libcef_dll_wrapper.a"
CEF_BUILD_VERSION="$CEF_CACHE/build/.atlas-cef-version"
SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
# The wrapper and helper can outlive an Xcode upgrade in the local cache.
CEF_BUILD_KEY="$(printf '%s\n' "$CEF_VERSION" "$SDK_PATH" "$(xcrun --sdk macosx --show-sdk-build-version)" "$(xcrun clang++ --version)")"
if [[ ! -f "$CEF_STATIC" ]] || [[ ! -f "$CEF_BUILD_VERSION" ]] || [[ "$(cat "$CEF_BUILD_VERSION")" != "$CEF_BUILD_KEY" ]]; then
  if command -v cmake >/dev/null 2>&1; then
    CEF_CMAKE="$(command -v cmake)"
  else
    CEF_CMAKE="$CEF_CACHE/cmake-python/cmake/data/bin/cmake"
    if [[ ! -x "$CEF_CMAKE" ]]; then
      python3 -m pip install --quiet --target "$CEF_CACHE/cmake-python" 'cmake>=3.21,<5'
    fi
  fi
  # Earlier builds generated the wrapper project inside .cef. CMake refuses
  # to reuse that cache for the checked-in project; discard only its generated
  # configuration, keeping the downloaded engine and other cached artifacts.
  CEF_CMAKE_CACHE="$CEF_CACHE/build/CMakeCache.txt"
  if [[ -f "$CEF_CMAKE_CACHE" ]] && [[ "$(sed -n 's/^CMAKE_HOME_DIRECTORY:INTERNAL=//p' "$CEF_CMAKE_CACHE")" != "$ROOT/script/cef-wrapper" ]]; then
    rm -f -- "$CEF_CMAKE_CACHE"
    rm -rf -- "$CEF_CACHE/build/CMakeFiles"
  fi
  "$CEF_CMAKE" -S "$ROOT/script/cef-wrapper" -B "$CEF_CACHE/build" \
    -DCEF_ROOT="$CEF_CACHE/current" -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release \
    -DUSE_SANDBOX=ON -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DCMAKE_OSX_SYSROOT="$SDK_PATH"
  # A future engine security update must not reuse a wrapper built against the
  # previous CEF ABI. The stamp is written only after the build succeeds.
  "$CEF_CMAKE" --build "$CEF_CACHE/build" --target libcef_dll_wrapper --clean-first -j 8
  printf '%s\n' "$CEF_BUILD_KEY" > "$CEF_BUILD_VERSION"
fi
CEF_HELPER="$CEF_CACHE/ctOS Helper"
if [[ ! -x "$CEF_HELPER" ]] || [[ "$ROOT/Sources/ChromiumHelper/main.mm" -nt "$CEF_HELPER" ]] || [[ "$CEF_STATIC" -nt "$CEF_HELPER" ]]; then
  xcrun clang++ -std=c++20 -fobjc-arc -mmacosx-version-min=14.0 -isysroot "$SDK_PATH" \
    -I "$CEF_CACHE/current" "$ROOT/Sources/ChromiumHelper/main.mm" \
    "$CEF_STATIC" -framework Cocoa -o "$CEF_HELPER"
fi
printf 'Chromium runtime ready: %s\n' "$CEF_VERSION"
