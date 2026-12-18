#!/bin/bash
# Isolated signed bundle and user launchd domain label. Never start the actual RelayService.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d /private/tmp/relay-install.XXXXXX)
export RELAY_HOME="$tmp/Home Space"
jobLabel="local.relay.sandbox.$(printf %s "$RELAY_HOME" | shasum -a 256 | cut -c1-16)"
domain="gui/$(id -u)"
job="$domain/$jobLabel"
cleanup() {
    launchctl bootout "$job" >/dev/null 2>&1 || true
    rm -rf -- "$tmp"
}
trap cleanup EXIT
base="$tmp/isolated"
src="$base/build/Relay.app"
dst="$RELAY_HOME/Applications/Relay.app"
support="$RELAY_HOME/Library/Application Support/Relay"
plist="$RELAY_HOME/Library/LaunchAgents/$jobLabel.plist"
mkdir -p "$base/scripts" "$src/Contents/MacOS" "$support" "$(dirname "$plist")"
cp scripts/install.sh scripts/uninstall.sh "$base/scripts/"
install_relay() { "$base/scripts/install.sh"; }
uninstall_relay() { "$base/scripts/uninstall.sh"; }
expect_failure() {
    if "$@" >/dev/null 2>&1; then
        echo "Expected failure: $*" >&2
        launchctl print "$job" 2>/dev/null | grep -E 'state =|pid =|runs =|exit code =' >&2 || true
        exit 1
    fi
}

make_bundle() {
    local version=$1 id=$2
    plutil -create xml1 "$src/Contents/Info.plist"
    plutil -insert CFBundleExecutable -string Relay "$src/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "$id" "$src/Contents/Info.plist"
    plutil -insert CFBundleVersion -string "$version" "$src/Contents/Info.plist"
    printf '#include <unistd.h>\nint main(void) { pause(); return 0; }\n' | clang -x c - -o "$src/Contents/MacOS/Relay"
    for exe in RelayService xray RelayAWG RelayAskPass; do cp "$src/Contents/MacOS/Relay" "$src/Contents/MacOS/$exe"; done
    codesign --force --deep --sign - "$src"
}
echo preserved > "$support/settings"
make_bundle 1 other.app
mkdir -p "$(dirname "$dst")"
ditto "$src" "$dst"
expect_failure uninstall_relay
make_bundle 1 local.relay.mac
expect_failure install_relay
[[ $(plutil -extract CFBundleIdentifier raw "$dst/Contents/Info.plist") == other.app ]]
mv "$dst" "$tmp/unrelated.app"
install_relay
[[ -d "$dst" && ! -e "$plist" ]]
echo invalid >> "$src/Contents/MacOS/xray"
expect_failure install_relay
codesign --verify --deep --strict "$dst"
old="$tmp/Former Location/Relay.app"
mkdir -p "$(dirname "$old")"
mv "$dst" "$old"
make_bundle 2 local.relay.mac
plutil -create xml1 "$plist"
plutil -insert Label -string "$jobLabel" "$plist"
plutil -insert ProgramArguments -xml '<array/>' "$plist"
plutil -insert ProgramArguments.0 -string "$old/Contents/MacOS/RelayService" "$plist"
plutil -insert RunAtLoad -bool true "$plist"
plutil -insert KeepAlive -bool true "$plist"
install_relay
expect_failure launchctl print "$job"
[[ $(plutil -extract ProgramArguments.0 raw "$plist") == "$dst/Contents/MacOS/RelayService" ]]
plutil -replace ProgramArguments.0 -string "$old/Contents/MacOS/RelayService" "$plist"
launchctl bootstrap "$domain" "$plist"
install_relay
[[ $(plutil -extract ProgramArguments.0 raw "$plist") == "$dst/Contents/MacOS/RelayService" ]]
[[ $(plutil -extract CFBundleVersion raw "$dst/Contents/Info.plist") == 2 ]]
launchctl print "$job" | grep -F "state = running" >/dev/null
# A valid signature does not guarantee the replacement service will stay up.
make_bundle 3 local.relay.mac
printf 'int main(void) { return 42; }\n' | clang -x c - -o "$src/Contents/MacOS/RelayService"
codesign --force --deep --sign - "$src"
expect_failure install_relay
[[ $(plutil -extract CFBundleVersion raw "$dst/Contents/Info.plist") == 2 ]]
launchctl print "$job" | grep -F "state = running" >/dev/null
# An agent can exit just after the first launchctl sample.
make_bundle 3 local.relay.mac
# Synchronize with a real sample instead of assuming a launchd timer deadline.
cat > "$base/launchctl" <<'SH'
#!/bin/bash
[[ $1 == print ]] || exec /bin/launchctl "$@"
sample=$(/bin/launchctl "$@") || exit $?
pid=$(awk '$1 == "pid" {print $3; exit}' <<< "$sample")
if [[ $pid =~ ^[0-9]+$ ]]; then touch "$RELAY_HOME/sample.$pid"; fi
printf '%s\n' "$sample"
SH
chmod +x "$base/launchctl"
clang -x c - -o "$src/Contents/MacOS/RelayService" <<C
#include <stdio.h>
#include <unistd.h>
int main(void) {
    char path[1024];
    snprintf(path, sizeof(path), "$RELAY_HOME/sample.%d", getpid());
    while (access(path, F_OK) != 0) usleep(10000);
    rename(path, "$RELAY_HOME/sampled");
    return 42;
}
C
codesign --force --deep --sign - "$src"
PATH="$base:$PATH" expect_failure install_relay
[[ -f "$RELAY_HOME/sampled" ]]
[[ $(plutil -extract CFBundleVersion raw "$dst/Contents/Info.plist") == 2 ]]
make_bundle 3 local.relay.mac
install_relay
[[ $(plutil -extract CFBundleVersion raw "$dst/Contents/Info.plist") == 3 ]]
launchctl print "$job" | grep -F "state = running" >/dev/null
echo private > "$support/gateway.json"
chmod 600 "$support/gateway.json"
uninstall_relay
[[ $(cat "$support/stopped.json") == private && ! -e "$support/gateway.json" ]]
[[ ! -e "$dst" && ! -e "$plist" && -d "$old" ]]
expect_failure launchctl print "$job"
uninstall_relay
if [[ -d build/Relay.app ]]; then
    ./scripts/install.sh
    ./scripts/install.sh
    codesign --verify --deep --strict "$dst"
    ./scripts/uninstall.sh
    [[ ! -e "$dst" ]]
    echo "Verified signed build"
fi
[[ $(cat "$support/settings") == preserved ]]
echo "Isolated installation tests passed"
