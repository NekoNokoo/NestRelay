#!/bin/bash
# User installation and a shared transactional removal path.
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."
fail() { echo "Relay: $*" >&2; exit 1; }
[[ $EUID != 0 ]] || fail "Run as the current user without sudo."
case "${1:-}" in
    "") action=install ;;
    --uninstall) action=uninstall ;;
    *) fail "Usage: scripts/install.sh [--uninstall]" ;;
esac
home=${RELAY_HOME:-$HOME}
[[ "$home" = /* && "$home" != / ]] || fail "Expected an absolute home directory."
label=local.relay.service
if [[ -n ${RELAY_HOME:-} ]]; then
    # Never operate on the user's live service when testing an alternate home.
    label="local.relay.sandbox.$(printf %s "$home" | shasum -a 256 | cut -c1-16)"
fi
domain="gui/$(id -u)"
job="$domain/$label"
apps="$home/Applications"
dst="$apps/Relay.app"
src="$PWD/build/Relay.app"
plist="$home/Library/LaunchAgents/$label.plist"
support="$home/Library/Application Support/Relay"
suffix=/Contents/MacOS/RelayService
read_key() { plutil -extract "$1" raw "$2"; }
verify() {
    local bundle="$1" exe
    [[ -d "$bundle" && ! -L "$bundle" ]] || fail "Invalid application at $bundle"
    [[ $(read_key CFBundleIdentifier "$bundle/Contents/Info.plist") == local.relay.mac &&
       $(read_key CFBundleExecutable "$bundle/Contents/Info.plist") == Relay ]] ||
        fail "Refusing to change an unrelated application at $bundle"
    for exe in Relay RelayService xray; do
        [[ -x "$bundle/Contents/MacOS/$exe" && ! -L "$bundle/Contents/MacOS/$exe" ]] ||
            fail "Missing or linked executable $exe"
    done
    codesign --verify --strict --deep "$bundle" || fail "Invalid signature at $bundle"
}
loaded() { launchctl print "$job" >/dev/null 2>&1; }
# KeepAlive can restart a crashing service. Require one stable first process.
stable_agent() {
    local i pid first=""
    for ((i=0; i<6; i++)); do
        sleep 0.5
        pid=$(launchctl print "$job" | awk '
            $1 == "state" && !state {state=$3}
            $1 == "pid" {pid=$3}
            $1 == "runs" {runs=$3}
            END {if (state == "running" && runs == 1 && pid > 0) print pid; else exit 1}
        ') || return 1
        [[ -z "$first" || "$pid" == "$first" ]] || return 1
        first=$pid
    done
}
unload() {
    launchctl bootout "$job" || return 1
    for ((i=0; i<100; i++)); do
        loaded || return 0
        sleep 0.1
    done
    return 1
}

if [[ "$action" == install ]]; then
    # Finder can add metadata to a synced source bundle. Verify executable content
    # here and check the complete, metadata-free staged copy strictly before use.
    [[ -d "$src" && ! -L "$src" ]] || fail "Missing build/Relay.app"
    codesign --verify --deep "$src" || fail "Invalid source signature"
fi
mkdir -p "$apps"
lock="$apps/.relay-install.lock"
mkdir "$lock" 2>/dev/null || fail "Installation already in progress at $lock"
stage=""
committed=0
unloaded=0
placed=0
updated=0
cleanup() {
    local result=$?
    trap - EXIT
    set +e
    if [[ -n "$stage" && $committed == 0 ]]; then
        if [[ $unloaded == 1 ]] && loaded; then unload || result=1; fi
        if [[ $placed == 1 ]]; then mv "$dst" "$stage/rejected.app" || result=1; fi
        if [[ -d "$stage/previous.app" && ! -e "$dst" ]]; then mv "$stage/previous.app" "$dst" || result=1; fi
        if [[ $updated == 1 ]]; then mv "$stage/agent.plist" "$plist" || result=1; fi
        if [[ $unloaded == 1 ]]; then launchctl bootstrap "$domain" "$plist" || result=1; fi
    fi
    if [[ -n "$stage" ]]; then
        if [[ $committed == 0 && ( -d "$stage/previous.app" || ( $updated == 1 && -e "$stage/agent.plist" ) ) ]]; then
            echo "Relay: retained recovery files in $stage" >&2
        else
            rm -rf -- "$stage"
        fi
    fi
    rmdir "$lock"
    exit "$result"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
stage=$(mktemp -d "$apps/.relay.XXXXXX")
if [[ -e "$dst" || -L "$dst" ]]; then verify "$dst"; fi
wasRunning=0
if loaded; then
    wasRunning=1
else
    # launchctl returns 113 only for an absent service. Do not mistake a denied
    # launchd query or a missing GUI domain for a safely stopped job.
    [[ $? == 113 ]] || fail "Cannot determine the user service state"
fi
if [[ -e "$plist" || -L "$plist" ]]; then
    [[ -f "$plist" && ! -L "$plist" && $(read_key Label "$plist") == "$label" ]] ||
        fail "Unexpected LaunchAgent file"
    old=$(read_key ProgramArguments.0 "$plist")
    [[ "$old" == /*/Relay.app"$suffix" ]] || fail "Unexpected service path in $plist"
    if [[ "$old" != "$dst$suffix" ]]; then
        if [[ "$action" == uninstall ]]; then fail "Service belongs to a different installation at $old"; fi
        if [[ -e "$old" || $wasRunning == 1 ]]; then verify "${old%$suffix}"; fi
    fi
    if [[ $wasRunning == 1 ]]; then
        launchctl print "$job" | grep -F "program = $old" >/dev/null || fail "Unexpected running service"
    fi
    cp -p "$plist" "$stage/agent.plist"
    cp "$plist" "$stage/next.plist"
    plutil -replace ProgramArguments.0 -string "$dst$suffix" "$stage/next.plist"
elif [[ $wasRunning == 1 ]]; then
    fail "Running agent has no matching property list"
fi
if [[ "$action" == install ]]; then
    ditto --norsrc "$src" "$stage/Relay.app"
    verify "$stage/Relay.app"
    for exe in RelayAWG RelayAskPass; do
        file="$stage/Relay.app/Contents/MacOS/$exe"
        [[ -x "$file" && ! -L "$file" ]] || fail "Missing or linked executable $exe"
    done
fi
if [[ $wasRunning == 1 ]]; then
    unload || fail "Unable to stop the previous service"
    unloaded=1
fi
if [[ -d "$dst" ]]; then mv "$dst" "$stage/previous.app"; fi
if [[ "$action" == install ]]; then
    mv "$stage/Relay.app" "$dst"
    placed=1
    if [[ -f "$stage/agent.plist" ]]; then
        mv "$stage/next.plist" "$plist"
        updated=1
    fi
    if [[ $wasRunning == 1 ]]; then
        launchctl bootstrap "$domain" "$plist"
        stable_agent || fail "Updated service failed to stay running"
    fi
    committed=1
    echo "Installed $dst"
else
    if [[ -f "$stage/agent.plist" ]]; then
        rm "$plist"
        updated=1
    fi
    if [[ -f "$support/gateway.json" && ! -L "$support" && ! -L "$support/gateway.json" &&
          ! -e "$support/stopped.json" && ! -L "$support/stopped.json" ]]; then
        mv "$support/gateway.json" "$support/stopped.json"
    fi
    committed=1
    echo "Removed $dst. Settings retained in $support"
fi
