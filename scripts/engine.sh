#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .cache
cd .cache
version=26.11.9
digest=233f0c66681cd0726f81a6b2b6ed6a5710869e312047b522e46ed53035bebd26
if [[ ! -f xray.zip ]]; then
  curl -fLsS --proto '=https' --proto-redir '=https' --retry 3 -o xray.download "https://github.com/XTLS/Xray-core/releases/download/v$version/Xray-macos-arm64-v8a.zip"
  echo "$digest  xray.download" | shasum -a 256 -c -
  mv xray.download xray.zip
fi
echo "$digest  xray.zip" | shasum -a 256 -c -
unzip -oq xray.zip xray LICENSE geoip.dat geosite.dat
chmod 755 xray
./xray version | grep -F "Xray $version "
cd ../Tools/RelayAWG
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/go/bin:$PATH"
command -v go >/dev/null || { echo "RelayAWG requires Go 1.26.1+" >&2; exit 1; }
GOOS=darwin GOARCH=arm64 go build -mod=readonly -trimpath -ldflags '-s -w' -o ../../.cache/RelayAWG .
go mod verify
