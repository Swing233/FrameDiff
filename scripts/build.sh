#!/bin/bash
set -euo pipefail

project="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$project/build}"
mkdir -p "$output"
output="$(cd "$output" && pwd)"
build="${FRAMEDIFF_BUILD_PATH:-$project/.build}"
cd "$project"

export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$build/module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$build/module-cache}"
mkdir -p "$build" "$CLANG_MODULE_CACHE_PATH"
build_options=(--scratch-path "$build" --cache-path "$build/cache" --arch arm64 -c release)
if swift build --help | grep -Fq -- '-debug-info-format'; then
    build_options+=(-debug-info-format none)
fi
# Optional for a build that already runs in an externally restricted process.
if [[ "${FRAMEDIFF_NO_NESTED_SANDBOX:-0}" == 1 ]]; then
    build_options+=(--disable-sandbox)
fi

swift build "${build_options[@]}" --product FrameDiff
swift build "${build_options[@]}" --product FrameDiffCheck
swift build "${build_options[@]}" --product FrameDiffUpdater
bin="$(swift build "${build_options[@]}" --show-bin-path)"
staging="$(mktemp -d "$output/.FrameDiff.XXXXXX")"
trap 'rm -rf "$staging"' EXIT

app="$staging/FrameDiff.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Helpers"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp "$bin/FrameDiff" "$app/Contents/MacOS/FrameDiff"
cp "$bin/FrameDiffUpdater" "$app/Contents/Helpers/FrameDiffUpdater"
codesign --force --sign - "$app/Contents/Helpers/FrameDiffUpdater"
swift -module-cache-path "$staging/icon-cache" scripts/make-icon.swift "$app/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
ditto "$app" "$output/FrameDiff.app"
printf '%s\n' "$output/FrameDiff.app" "$bin/FrameDiffCheck"
