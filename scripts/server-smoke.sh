#!/usr/bin/env bash
# Runs a packaged agterm-server tarball on a host of its architecture: its binaries start and report the tarball's
# version, and a server on a scratch state directory opens a console session through its zmx, runs a typed command and
# closes the session, all driven by the tarball's own agtermctl.
# usage: scripts/server-smoke.sh agterm-server-VERSION-linux-ARCH.tar.gz
set -euo pipefail

die() { echo "server-smoke: $*" >&2; exit 1; }

tarball="${1:-}"
[[ -f "$tarball" ]] || die "usage: $0 agterm-server-VERSION-linux-ARCH.tar.gz"
name="${tarball##*/}"
arch="${name##*-linux-}"
arch="${arch%.tar.gz}"
version="${name#agterm-server-}"
version="${version%-linux-*}"
[[ "$(uname -m)" == "$arch" ]] || die "$name is $arch, this host is $(uname -m)"

# short: the control socket's path caps near 108 bytes
work="$(mktemp -d /tmp/agsmoke.XXXXXX)"
server=0
cleanup() {
  if [[ "$server" != 0 ]]; then
    kill "$server" 2>/dev/null || true
    wait "$server" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT
pkg="$work/pkg"
mkdir "$pkg"
tar -xzf "$tarball" -C "$pkg"

reported="$("$pkg/agterm-server" --version)"
echo "agterm-server --version: $reported"
[[ "$reported" == "$version" ]] || die "agterm-server reports $reported, the tarball is $version"
echo "zmx version: $("$pkg/zmx" version)"

export AGTERM_STATE_DIR="$work/state"
# a host with no login session, a container, still gives the server somewhere for its zmx sockets
if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
  export XDG_RUNTIME_DIR="$work/run"
  mkdir -m 700 "$XDG_RUNTIME_DIR"
fi
"$pkg/agterm-server" >"$work/server.log" 2>&1 &
server=$!
ctl() { "$pkg/agtermctl" "$@" --json; }
fail() {
  echo "--- server log" >&2
  cat "$work/server.log" >&2 || true
  die "$*"
}

answer=""
for _ in $(seq 50); do
  answer="$(ctl version 2>/dev/null)" && break
  kill -0 "$server" 2>/dev/null || fail "agterm-server exited"
  sleep 0.2
done
[[ "$(jq -r .result.app.version <<<"$answer")" == "$version" ]] || fail "the server's control socket answered: $answer"
echo "agtermctl version: $(jq -c .result.app <<<"$answer")"

session="$(ctl session new --name smoke | jq -r .result.id)"
[[ -n "$session" && "$session" != null ]] || fail "session new created no session"
# the expected line is the shell's arithmetic, so the echoed command line cannot match it
marker="agterm-smoke-$$"
ctl session type "echo $marker-\$((6 * 7))"$'\n' --target "$session" >/dev/null || fail "session type failed"
text=""
for _ in $(seq 100); do
  text="$(ctl session text --target "$session" | jq -r .result.text)"
  grep -q "^$marker-42 *$" <<<"$text" && break
  sleep 0.2
done
grep -q "^$marker-42 *$" <<<"$text" || fail "the console never printed $marker-42; its screen:"$'\n'"$text"
echo "console printed $marker-42"
ctl session close --target "$session" >/dev/null || fail "session close failed"
echo "server-smoke: $name passed"
