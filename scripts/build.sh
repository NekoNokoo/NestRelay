#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if command -v xcodegen >/dev/null; then xcodegen generate; fi
derived="${RELAY_DERIVED_DATA:-$HOME/Library/Caches/RelayBuild/DerivedData}"
xcodebuild -quiet -project Relay.xcodeproj -scheme Relay -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$derived" build
app="$derived/Build/Products/Release/Relay.app"
codesign --verify --strict --deep "$app"
mkdir -p build
staging=$(mktemp -d build/release.XXXXXX)
ditto --norsrc "$app" "$staging/Relay.app"
if [[ -e build/Relay.app ]]; then mv build/Relay.app "$staging/previous.app"; fi
mv "$staging/Relay.app" build/Relay.app
if [[ -d "$staging/previous.app" ]]; then rm -r "$staging/previous.app"; fi
rmdir "$staging"
codesign --verify --deep build/Relay.app
ditto -c -k --norsrc --keepParent "$app" build/Relay-arm64.zip
echo "$PWD/build/Relay.app"
