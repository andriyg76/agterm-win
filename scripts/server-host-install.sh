#!/usr/bin/env bash
# agterm-server's host-side install, shipped in its tarball as install.sh and run on the host from the directory the
# tarball was swapped into: the user unit (written once), linger, start or restart, the running server's answer, the
# agent hooks. Exit 0 installed, 3 installed with the agent hooks incomplete, 4 installed and enabled but not started
# because the user manager runs without a reachable bus, anything else failed. Where systemd is not pid 1 (a container)
# the server runs as a detached process instead, which nothing restarts. --start only starts an installed server.
set -euo pipefail
lib="$HOME/.local/lib/agterm-server"
unit="$HOME/.config/systemd/user/agterm-server.service"
start_only=0
[[ "${1:-}" == --start ]] && start_only=1

# the server's own resolution, which a detached start's log and check follow
state="${AGTERM_STATE_DIR:-}"
if [[ -z "$state" ]]; then
  if [[ "${XDG_STATE_HOME:-}" == /* ]]; then state="$XDG_STATE_HOME/agterm"; else state="$HOME/.local/state/agterm"; fi
fi

# a detached server, the old one stopped first: its binary may already be the unpack's deleted `.old` copy
start_detached() {
  local pid exe alive stopped=()
  if ((start_only)) && "$lib/agtermctl" version >/dev/null 2>&1; then return 0; fi
  for exe in /proc/[0-9]*/exe; do
    pid="${exe#/proc/}"
    pid="${pid%/exe}"
    [[ "$(readlink "$exe" 2>/dev/null)" == "$lib"*/agterm-server* ]] && kill "$pid" 2>/dev/null && stopped+=("$pid") || true
  done
  # gone, not only silent: one still exiting holds the state folder, and the new server would refuse it and exit (#868);
  # a zombie has closed its files
  for _ in $(seq 50); do
    alive=0
    for pid in "${stopped[@]}"; do [[ -r /proc/$pid/stat && "$(sed 's/.*) //' "/proc/$pid/stat")" != Z* ]] && alive=1; done
    ((alive)) || break
    sleep 0.2
  done
  command -v setsid >/dev/null 2>&1 || { echo "install-server: no systemd and no setsid to start agterm-server with" >&2; exit 1; }
  # no session manager made a runtime directory; viewers take the zmx directory from the server's endpoint
  if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
    XDG_RUNTIME_DIR="/tmp/agterm-runtime-$(id -u)"
    export XDG_RUNTIME_DIR
    [[ -d "$XDG_RUNTIME_DIR" ]] || mkdir -m 700 "$XDG_RUNTIME_DIR"
    [[ -O "$XDG_RUNTIME_DIR" ]] || { echo "install-server: $XDG_RUNTIME_DIR belongs to another user" >&2; exit 1; }
  fi
  mkdir -p "$state"
  setsid "$lib/agterm-server" </dev/null >>"$state/agterm-server.log" 2>&1 &
  for _ in $(seq 150); do "$lib/agtermctl" version >/dev/null 2>&1 && break; sleep 0.2; done
  "$lib/agtermctl" version || { echo "install-server: agterm-server is not answering; see $state/agterm-server.log" >&2; exit 1; }
  echo "no systemd user manager: started agterm-server as a detached process; nothing restarts it after the host or container restarts"
}

mkdir -p "$HOME/.local/bin"
ln -sfn "$lib/agtermctl" "$HOME/.local/bin/agtermctl"
ln -sfn "$lib/agterm-server" "$HOME/.local/bin/agterm-server"

if [[ "$(cat /proc/1/comm 2>/dev/null)" != systemd ]]; then
  start_detached
  ((start_only)) && exit 0
else
mkdir -p "$(dirname "$unit")"

# written once, so a user's edits and drop-ins survive an upgrade
if [[ ! -e "$unit" ]]; then
  cat >"$unit" <<'UNIT'
[Unit]
Description=agterm server

[Service]
ExecStart=%h/.local/lib/agterm-server/agterm-server
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
Restart=on-failure
RestartSec=1

[Install]
WantedBy=default.target
UNIT
  echo "wrote $unit"
fi

# without linger the user manager stops at the last logout and takes the server and every pane with it
user="$(id -un)"
if [[ "$(loginctl show-user "$user" -p Linger --value 2>/dev/null || true)" != yes ]]; then
  if ! loginctl enable-linger "$user" 2>/dev/null; then
    echo "install-server: lingering is off for $user and enabling it was refused." >&2
    echo "Without it systemd stops agterm-server and every session at your last logout." >&2
    echo "Ask an administrator to run: loginctl enable-linger $user, then run this again." >&2
    exit 1
  fi
  echo "enabled lingering for $user"
fi

# lingering just enabled starts the user manager in the background, and a command with no login session (docker exec,
# wsl.exe) can get here before its bus answers
for _ in $(seq 50); do systemctl --user show-environment >/dev/null 2>&1 && break; sleep 0.2; done
if ! systemctl --user show-environment >/dev/null 2>&1; then
  heal=0
  "$lib/agterm-server" heal-user-manager || heal=$?
  case "$heal" in
    0) echo "the systemd user manager's bus was hidden by a mount over ${XDG_RUNTIME_DIR:-/run/user/$(id -u)}; restored it" ;;
    3) echo "install-server: no systemd user manager runs for $user; agterm-server needs one." >&2; exit 1 ;;
    *)
      # enabled the way systemctl would, so the manager starts it at its next start
      wants="$(dirname "$unit")/default.target.wants"
      mkdir -p "$wants"
      ln -sfn "$unit" "$wants/agterm-server.service"
      echo "install-server: the systemd user manager runs, but its bus in ${XDG_RUNTIME_DIR:-/run/user/$(id -u)} is unreachable." >&2
      echo "agterm-server is enabled and starts the next time the user manager starts; restart it, or the host, to start it now." >&2
      exit 4 ;;
  esac
fi

systemctl --user daemon-reload
systemctl --user enable agterm-server >/dev/null 2>&1
if systemctl --user is-active --quiet agterm-server; then
  ((start_only)) || systemctl --user restart agterm-server
else
  systemctl --user start agterm-server
fi

# a kept unit may move the state directory by environment, EnvironmentFile or --state-dir, so the CLI runs with the
# running server's own environment, state flag and working directory, and resolves the socket the way it did
pid=0
for _ in $(seq 50); do
  pid="$(systemctl --user show -p MainPID --value agterm-server)"
  [[ "$pid" != 0 && -r "/proc/$pid/environ" ]] && break
  sleep 0.2
done
[[ "$pid" != 0 ]] || { echo "install-server: agterm-server did not start" >&2; exit 1; }
mapfile -d '' environment <"/proc/$pid/environ"
mapfile -d '' arguments <"/proc/$pid/cmdline"
ctl=(env -i "${environment[@]}")
for ((i = 1; i < ${#arguments[@]}; i++)); do
  case "${arguments[i]}" in
    --state-dir) ctl+=("AGTERM_STATE_DIR=${arguments[i + 1]:-}") ;;
    --state-dir=*) ctl+=("AGTERM_STATE_DIR=${arguments[i]#--state-dir=}") ;;
  esac
done
ctl+=("$lib/agtermctl" version)
cd "/proc/$pid/cwd"
# a busy host can take over ten seconds to bring the server up
for _ in $(seq 150); do "${ctl[@]}" >/dev/null 2>&1 && break; sleep 0.2; done
"${ctl[@]}" || { echo "install-server: agterm-server is not answering" >&2; exit 1; }
cd "$HOME"
((start_only)) && exit 0
fi

status=0
# a login shell, so the PATH and OpenCode variables are the ones an agent started in a pane sees; csh and tcsh
# take -l only as their sole flag, so they read the command from stdin
shell="${SHELL:-/bin/sh}"
install_hooks() {
  case "${shell##*/}" in
    csh | tcsh) printf '%s\n' "$lib/agterm-server install-hooks" | "$shell" -l ;;
    *) "$shell" -lc "$lib/agterm-server install-hooks" ;;
  esac
}
if ! install_hooks; then
  echo "install-server: the agent hooks install is incomplete; see above, then run ~/.local/bin/agterm-server install-hooks" >&2
  status=3
fi

# this script runs as a plain ssh command, so its PATH is the one the note is about
if ! command -v agtermctl >/dev/null 2>&1; then
  echo "note: a plain ssh command does not find agtermctl, because that shell's PATH lacks ~/.local/bin."
  echo "agterm's own remote commands add it themselves; for your scripts use ~/.local/bin/agtermctl or add it to PATH."
fi
exit "$status"
