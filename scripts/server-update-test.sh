#!/usr/bin/env bash
# server-update-test.sh checks `agterm-server update` (#609) on Linux end to end, in a test HOME, the same steps as
# server-update-test.ps1: a build stamped as FROM swapped into the released FROM server, --check, a refused run from
# another folder, the update, the new version answering, the session's zmx keeping its pid and its text.
# Run it in a container (systemd not pid 1, so install.sh starts a detached server and writes no user unit), e.g.
#   docker run --rm -v "$PWD":/src -v /tmp/out:/out swift:6.3.2 bash /src/scripts/server-update-test.sh /out
# Every step's output goes to RESULTS/server-update-test.log. Exit 0 when every check passes.
set -uo pipefail
results="${1:?usage: server-update-test.sh RESULTS [FROM] [STAMPED-SERVER]}"
from="${2:-0.47.1}"
server="${3:-}"
repo="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$results"
exec > >(tee "$results/server-update-test.log") 2>&1
[[ "$(cat /proc/1/comm 2>/dev/null)" != systemd ]] || { echo "run it in a container: on a systemd host install.sh writes a user unit"; exit 2; }
failures=0
check() { if eval "$1"; then echo "PASS $2"; else echo "FAIL $2"; failures=$((failures + 1)); fi; }
command -v curl >/dev/null || { apt-get update -qq >/dev/null && apt-get install -y -qq curl ca-certificates >/dev/null 2>&1; }

echo "== 1. stamped build ($from-agw)"
if [[ -z "$server" ]]; then
  version="$repo/agtermCore/Sources/AgtermServerKit/ServerVersion.swift"
  cp "$version" "$results/ServerVersion.swift.orig"
  trap 'cp "$results/ServerVersion.swift.orig" "$version"' EXIT
  sed -i "s/current = \"0.0.0\"/current = \"$from-agw\"/" "$version"
  (cd "$repo/agtermCore" && swift build --product agterm-server 2>&1 | grep -E "error|Build complete" | tail -3)
  cp "$results/ServerVersion.swift.orig" "$version" && trap - EXIT && rm "$results/ServerVersion.swift.orig"
  server="$results/agterm-server-stamped"
  cp "$repo/agtermCore/.build/debug/agterm-server" "$server"
fi
stamped="$("$server" --version 2>&1)"
check '[[ "$stamped" == "$from-agw" ]]' "the stamped build reports $from-agw (got $stamped)"

echo "== 2. install $from into a test HOME"
export HOME="$results/home" XDG_RUNTIME_DIR="$results/run"
rm -rf "$HOME" "$XDG_RUNTIME_DIR" && mkdir -p "$HOME/.local/lib/agterm-server" && mkdir -m 700 "$XDG_RUNTIME_DIR"
lib="$HOME/.local/lib/agterm-server"
curl -fsSL "https://github.com/andriyg76/agterm-win/releases/download/v$from/agterm-server-$from-agw-linux-x86_64.tar.gz" | tar -xz -C "$lib"
bash "$lib/install.sh" 2>&1 | tail -3
check '"$lib/agtermctl" version >/dev/null 2>&1' "agterm-server $from installs and answers"
session="$("$lib/agtermctl" session new --name update-test 2>&1 | tail -1)"
has_marker() { for _ in $(seq 30); do "$lib/agtermctl" session text --target "$session" 2>&1 | grep -q '^before-update' && return 0; sleep 0.5; done; return 1; }
sleep 2
"$lib/agtermctl" session type --target "$session" $'echo before-update\r' >/dev/null 2>&1
check has_marker "the session shows the marker it was typed"
zmx_pids() { for exe in /proc/[0-9]*/exe; do [[ "$(readlink "$exe" 2>/dev/null)" == "$lib"*/zmx* ]] && { p="${exe#/proc/}"; echo "${p%/exe}"; }; done | sort -n | paste -sd,; }
zmx_before="$(zmx_pids)"
echo "session $session, zmx $zmx_before"
check '[[ -n "$zmx_before" ]]' "the live session runs under zmx"

echo "== 3. stamped build in place of the installed server"
# the old server is stopped and gone before the start: one still holding the state folder makes the new one exit
server_pids() { for exe in /proc/[0-9]*/exe; do [[ "$(readlink "$exe" 2>/dev/null)" == "$lib"/agterm-server* ]] && { p="${exe#/proc/}"; echo "${p%/exe}"; }; done; }
pids="$(server_pids)"; [[ -n "$pids" ]] && kill $pids
for _ in $(seq 50); do [[ -z "$(server_pids)" ]] && break; sleep 0.2; done
cp "$server" "$lib/agterm-server.stamped" && mv -f "$lib/agterm-server.stamped" "$lib/agterm-server"
bash "$lib/install.sh" --start 2>&1 | tail -2
answer="$("$lib/agtermctl" version 2>&1)"; echo "$answer"
check '[[ "$answer" == *"server: $from-agw"* ]]' "the stamped server runs and answers $from-agw"

echo "== 4. check, and a run from another folder"
out="$("$lib/agterm-server" update --check 2>&1)"; code=$?; echo "$out"
check '[[ $code -eq 0 && "$out" == *"is available"* ]]' "update --check reports a newer release"
out="$("$server" update 2>&1)"; code=$?; echo "$out"
check '[[ $code -eq 1 && "$out" == *"update the installed copy"* ]]' "update run from another folder refuses"

echo "== 5. update"
"$lib/agterm-server" update 2>&1 | tee "$results/agterm-server-update.log"; code=${PIPESTATUS[0]}
check '[[ $code -eq 0 ]]' "update installs and restarts the server"
installed="$("$lib/agterm-server" --version 2>&1)"
check '[[ "$installed" != "$from-agw" && "$installed" =~ ^[0-9]+\.[0-9]+\.[0-9]+-agw$ ]]' "the installed server is now $installed"
answer="$("$lib/agtermctl" version 2>&1)"; echo "$answer"
check '[[ "$answer" == *"$installed"* ]]' "the running server answers $installed"
zmx_after="$(zmx_pids)"
echo "zmx after: $zmx_after"
check '[[ "$zmx_before" == "$zmx_after" ]]' "the session's zmx keeps its pid"
check has_marker "the session keeps its text"
echo "== leftovers in lib"; ls "$HOME/.local/lib"
cp "$HOME/.local/state/agterm/agterm-server.log" "$results/" 2>/dev/null
for exe in /proc/[0-9]*/exe; do [[ "$(readlink "$exe" 2>/dev/null)" == "$HOME"/* ]] && { p="${exe#/proc/}"; kill "${p%/exe}" 2>/dev/null; }; done
echo "== $failures failed"
exit $((failures > 0))
