#!/bin/bash
# Run only on a locally built, trusted release archive.
set -euo pipefail
cd "$(dirname "$0")/.."
archive=${1:-build/Relay-arm64.zip}
work=$(mktemp -d /private/tmp/nest-verify.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
ditto -x -k "$archive" "$work"
app="$work/Relay.app"
codesign --verify --strict --deep "$app"
plist="$app/Contents/Info.plist"
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == local.relay.mac ]]
[[ $(plutil -extract CFBundleDisplayName raw "$plist") == 'Nest Relay' ]]
for name in Relay RelayService RelayAskPass RelayAWG xray; do
    binary="$app/Contents/MacOS/$name"
    [[ -x "$binary" ]]
    lipo "$binary" -verify_arch arm64
    codesign --verify --strict "$binary"
done
res="$app/Contents/Resources"
for name in LICENSE-v2fly Go-Stdlib-LICENSE.txt Go-Licenses.txt OFL-JetBrainsMono.txt OFL-Manrope.txt RegionalBasic.txt RegionalExtended.txt Relay.icns; do
    cmp "Resources/$name" "$res/$name"
done
cmp .cache/LICENSE "$res/Xray-LICENSE"
for name in geoip.dat geosite.dat; do cmp ".cache/$name" "$res/$name"; done
if find "$app" \( -name '*.sqlite*' -o -name '*.pem' -o -name '*.key' -o -name '*.log' -o -name '*.backup' -o -name 'gateway.json' -o -name 'deployment.json' -o -name 'runtime.json' \) | grep .; then
    exit 1
fi
shasum -a 256 "$archive"
