#!/bin/bash
# Builds dist.noindex/Kaizen Player.app (arm64) with FFmpeg's dylibs copied inside,
# so the app keeps working after Homebrew upgrades ffmpeg. Then runs the format self-test if media is given:
#   ./build.sh [path/to/test-media-folder]
set -euo pipefail
project_dir="$(cd "$(dirname "$0")" && pwd)"
build_dir="$project_dir/.build-local/arm64"
output_dir="$project_dir/dist.noindex"
mkdir -p "$output_dir"

swift build --package-path "$project_dir" --scratch-path "$build_dir" -c release -j 2 \
    --triple arm64-apple-macosx26.0 2>&1 | grep -E "error:|Compiling|Build complete" | grep -v "search path" || true
bin="$(swift build --package-path "$project_dir" --scratch-path "$build_dir" -c release \
    --triple arm64-apple-macosx26.0 --show-bin-path)/KaizenPlayer"
[ -f "$bin" ] || { echo "Build failed"; exit 1; }

app="$output_dir/Kaizen Player.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp "$bin" "$app/Contents/MacOS/KaizenPlayer"
cp "$project_dir/Info.plist" "$app/Contents/Info.plist"
cp "$project_dir/Resources/AppIcon.icns" "$app/Contents/Resources/"
/usr/bin/python3 "$project_dir/tools/bundle_dylibs.py" "$app"
codesign --force --sign - "$app/Contents/Frameworks/"*.dylib >/dev/null 2>&1
codesign --force --sign - "$app" 2>/dev/null
codesign --verify --deep --strict "$app"
printf 'Built %s (%s)\n' "$app" "$(du -sh "$app" | cut -f1)"

if [ -n "${1:-}" ]; then
    "$app/Contents/MacOS/KaizenPlayer" --selftest "$1" | tail -25
fi
