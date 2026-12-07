#!/bin/bash
# cli-cases.sh runs `agtermctl server probe|start` against a headless agterm-linux host in Docker (#396, cases 1-3):
#   3  agterm-linux installed, stopped, no server: start-server-or-wait; no flag exits 5 naming both flags,
#      --start-server exits 1 pointing at `server install`, --wait-terminal exits 0 once agterm-linux answers
#   1  agterm-linux running with Live sessions: running terminal, attach; start exits 0 and installs nothing
#   2  agterm-linux running without Live sessions: cannot-serve, refuse; start exits 1 with the refusal
# Usage: cli-cases.sh AGTERMCTL   (the Linux x86_64 agtermctl under test; needs docker, ssh, ssh-keygen and jq)
set -u

CTL="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
HERE="$(cd "$(dirname "$0")" && pwd)"
IMAGE="${AGTERM_LINUX_DESKTOP_IMAGE:-agterm-linux-desktop:cli}"
BOX="agterm-linux-cli-$$"
WORK="$(mktemp -d)"
FAILED=0

cleanup() { docker rm -f "$BOX" >/dev/null 2>&1; rm -rf "$WORK"; }
trap cleanup EXIT
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; FAILED=$((FAILED + 1)); }
as_user() { docker exec -u agterm "$BOX" "$@"; }
helper() { as_user /usr/local/bin/linux-desktop.sh "$@"; }
probe() { "$CTL" server probe box -F "$WORK/ssh_config" --json; }
start() { "$CTL" server start box -F "$WORK/ssh_config" "$@" >"$WORK/out" 2>&1; echo $?; }

docker build -q -t "$IMAGE" "$HERE" >/dev/null || { echo "FAIL image build"; exit 1; }
docker run -d --name "$BOX" --hostname agterm-linux --privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock \
    -p 127.0.0.1::22 "$IMAGE" >/dev/null || { echo "FAIL container start"; exit 1; }
for _ in $(seq 1 60); do
    state="$(docker exec "$BOX" systemctl is-system-running 2>/dev/null)"
    [[ "$state" == running || "$state" == degraded ]] && break
    sleep 1
done
ssh-keygen -q -t ed25519 -N "" -f "$WORK/key"
docker exec -i "$BOX" sh -c 'cat > /home/agterm/.ssh/authorized_keys && chown agterm:agterm /home/agterm/.ssh/authorized_keys \
    && chmod 600 /home/agterm/.ssh/authorized_keys' < "$WORK/key.pub"
port="$(docker port "$BOX" 22/tcp | head -1 | sed 's/.*://')"
cat > "$WORK/ssh_config" <<EOF
Host box
  HostName 127.0.0.1
  Port $port
  User agterm
  IdentityFile $WORK/key
  IdentitiesOnly yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
EOF
for _ in $(seq 1 30); do ssh -F "$WORK/ssh_config" -o BatchMode=yes box true 2>/dev/null && break; sleep 1; done

# case 3: installed, stopped, no server
answer="$(probe)"
step="$(jq -r .action.step <<<"$answer")"
[[ "$step" == start-server-or-wait && "$(jq -r .terminalInstalled <<<"$answer")" == true ]] \
    && pass "3 probe: start-server-or-wait" || fail "3 probe: $answer"
code="$(start)"
[[ "$code" == 5 ]] && grep -q -- "--start-server" "$WORK/out" && grep -q -- "--wait-terminal" "$WORK/out" \
    && pass "3 start: exit 5 naming both flags" || fail "3 start: exit $code: $(cat "$WORK/out")"
code="$(start --start-server)"
[[ "$code" == 1 ]] && grep -q "server install" "$WORK/out" \
    && pass "3 start --start-server: exit 1 pointing at server install" || fail "3 start --start-server: exit $code: $(cat "$WORK/out")"
helper live on >/dev/null 2>&1; helper terminal-stop >/dev/null 2>&1
(sleep 10; helper terminal-start >/dev/null 2>&1) &
code="$(start --wait-terminal 60)"
wait
[[ "$code" == 0 ]] && pass "3 start --wait-terminal 60: exit 0" || fail "3 start --wait-terminal: exit $code: $(cat "$WORK/out")"

# case 1: running with Live sessions
answer="$(probe)"
[[ "$(jq -r .running.kind <<<"$answer")" == terminal && "$(jq -r .action.step <<<"$answer")" == attach ]] \
    && pass "1 probe: running terminal, attach" || fail "1 probe: $answer"
code="$(start)"
[[ "$code" == 0 ]] && pass "1 start: exit 0 ($(head -1 "$WORK/out"))" || fail "1 start: exit $code: $(cat "$WORK/out")"
as_user test -e /home/agterm/.local/lib/agterm-server/agterm-server \
    && fail "1 an agterm-server got installed" || pass "1 no agterm-server installed"

# case 2: running without Live sessions
helper live off >/dev/null 2>&1
answer="$(probe)"
[[ "$(jq -r .running.kind <<<"$answer")" == cannot-serve && "$(jq -r .action.step <<<"$answer")" == refuse ]] \
    && pass "2 probe: cannot-serve, refuse" || fail "2 probe: $answer"
code="$(start)"
[[ "$code" == 1 && -s "$WORK/out" ]] && pass "2 start: exit 1 ($(head -1 "$WORK/out"))" || fail "2 start: exit $code: $(cat "$WORK/out")"

[[ "$FAILED" == 0 ]] || { as_user sh -c 'tail -n 40 ~/.cache/linux-desktop/agterm-linux.log' 2>&1; }
echo "$FAILED failed"
exit $((FAILED > 0))
