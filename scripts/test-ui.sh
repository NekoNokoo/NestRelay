#!/bin/bash
# Render synthetic models to hidden windows, never start Relay or load a saved profile.
set -eu
cd "$(dirname "$0")/.."
dir=.cache/ui/Contents
mkdir -p "$dir/MacOS" "$dir/Resources"
cp Resources/{*.ttf,Regional*.txt} "$dir/Resources/"
cp Resources/*.ttf "$dir/MacOS/"
xcrun swiftc -DRELAY_PREVIEW -parse-as-library -target arm64-apple-macos14.0 -module-cache-path .cache/modules \
    Sources/Core/*.swift Sources/App/*.swift scripts/Preview.swift -o "$dir/MacOS/Preview"
"$dir/MacOS/Preview" -language ru
"$dir/MacOS/Preview" -language en
