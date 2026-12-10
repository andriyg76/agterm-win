#!/usr/bin/env bash
# Sourced, not executed: paste these functions into ~/.bashrc, or source this file from there.
# bash port of opencode-resume.zsh. See README.md.

# opencode: per-agterm-tab session resume.
# Maps the tab's own uuid (AGTERM_SESSION_ID) to an opencode session id under
# ~/.local/state/opencode/agterm/, so restoring the terminal resumes that tab's own
# conversation instead of starting fresh.
# Requires: agterm (exports AGTERM_SESSION_ID, restores running commands) + bash 4.4+.

# Session ids of the current project, most recently updated first.
# opencode keeps sessions in sqlite, so the CLI is the only supported way to ask. The list is
# scoped to the project while --session is not scoped at all, so anything listed is resumable.
_agterm_opencode_sessions() {
  local line
  command opencode session list --format json 2>/dev/null | while read -r line; do
    line=${line%$'\r'}                              # a Windows opencode.exe may print CRLF
    [[ $line == '"id": "ses_'* ]] || continue      # one field per line, so a title cannot fake an id line
    line=${line#*: \"}
    printf '%s\n' "${line%%\"*}"
  done
}

_agterm_opencode_has() {                           # zsh's (( ${list[(Ie)id]} ))
  local id=$1 x; shift
  for x in "$@"; do [[ $x == "$id" ]] && return 0; done
  return 1
}

# agterm-win replays a captured argv by the program's Windows path, which no function catches, so
# under Git Bash the pane's restore line is pinned to the bare command while it runs.
_agterm_opencode_pin() {
  [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]] || return 0
  local AGTERMCTL=${AGTERMCTL:-agtermctl}
  local -a where=(--target "$AGTERM_SESSION_ID")
  [[ -n ${AGTERM_PANE_ID:-} ]] && where+=(--pane-id "$AGTERM_PANE_ID")
  [[ -n ${AGTERM_SOCKET:-} ]] && where+=(--socket "$AGTERM_SOCKET")
  "$AGTERMCTL" session restore "$@" "${where[@]}" >/dev/null 2>&1 || true
}

opencode() {
  local sid=${AGTERM_SESSION_ID,,}
  [[ -z $sid ]] && { command opencode "$@"; return; }              # not in an agterm tab -> passthrough

  local mapf=${XDG_STATE_HOME:-$HOME/.local/state}/opencode/agterm/$sid
  local cid=''; [[ -f $mapf ]] && cid=$(<"$mapf")
  cid=${cid%$'\r'}

  if [[ ( $1 == -s || $1 == --session ) && -n $cid && $2 == "$cid" ]]; then
    shift 2                                                        # restore replayed our own flag -> re-decide below
  else
    local a
    for a in "$@"; do                                              # user steering a session/subcommand?
      case $a in
        -s|--session|--session=*|-c|--continue|--fork|-h|--help|-v|--version|\
        run|attach|serve|web|acp|mcp|models|stats|export|import|session|plugin|plug|db|\
        debug|agent|providers|auth|github|pr|upgrade|uninstall|completion)
          command opencode "$@"; return ;;                         # -> hand off untouched
      esac
    done
  fi

  local pin=opencode rc
  (( $# )) && pin+=$(printf ' %q' "$@")
  _agterm_opencode_pin "$pin"
  _agterm_opencode_run "$mapf" "$cid" "$@"
  rc=$?
  _agterm_opencode_pin --clear
  return $rc
}

_agterm_opencode_run() {
  local mapf=$1 cid=$2; shift 2
  local -a before after
  mapfile -t before < <(_agterm_opencode_sessions)                 # what existed before this run
  if [[ -n $cid ]] && _agterm_opencode_has "$cid" "${before[@]}"; then
    command opencode --session "$cid" "$@"                         # this tab's session is still there -> continue it
    return
  fi

  command opencode "$@"                                            # nothing to resume -> plain run, then adopt what it made
  local rc=$? id
  mapfile -t after < <(_agterm_opencode_sessions)
  for id in "${after[@]}"; do
    [[ -n $id ]] || continue
    _agterm_opencode_has "$id" "${before[@]}" && continue          # was already there -> not this run's
    command mkdir -p "${mapf%/*}" && printf '%s\n' "$id" > "$mapf"
    break
  done
  return $rc
}
