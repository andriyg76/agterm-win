#!/usr/bin/env bash
# Sourced, not executed: paste both functions into ~/.bashrc, or source this file from there.
# The mapping they read is written by codex-resume-hook.sh, a Codex SessionStart hook.
# bash port of codex-resume.zsh. See README.md.

# Codex CLI: per-agterm-tab session resume.
# Maps the tab's own uuid (AGTERM_SESSION_ID) to a codex session id under ~/.codex/agterm/,
# so restoring the terminal resumes that tab's own conversation instead of starting fresh.
# Requires: agterm (exports AGTERM_SESSION_ID, restores running commands) + bash 4.4+.
_codex_rollout_root_id() {
  local file=$1 line candidate
  local id=${file##*/}
  id=${id%.*}
  id=${id: -36}
  # Codex currently writes compact session_meta JSON with payload.session_id as the
  # first session_id field; the UUID shape check preserves the filename fallback.
  if IFS= read -r line < "$file" &&
      [[ $line == *'"type":"session_meta"'* && $line == *'"session_id":"'* ]]; then
    candidate=${line#*'"session_id":"'}
    candidate=${candidate%%\"*}
    [[ $candidate == ????????-????-????-????-???????????? ]] && id=$candidate
  fi
  [[ $id == ????????-????-????-????-???????????? ]] && printf '%s\n' "$id"
}

# agterm-win replays a captured argv by the program's Windows path, which no function catches, so
# under Git Bash the pane's restore line is pinned to the bare command while it runs.
_codex_resume_pin() {
  [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]] || return 0
  local AGTERMCTL=${AGTERMCTL:-agtermctl}
  local -a where=(--target "$AGTERM_SESSION_ID")
  [[ -n ${AGTERM_PANE_ID:-} ]] && where+=(--pane-id "$AGTERM_PANE_ID")
  [[ -n ${AGTERM_SOCKET:-} ]] && where+=(--socket "$AGTERM_SOCKET")
  "$AGTERMCTL" session restore "$@" "${where[@]}" >/dev/null 2>&1 || true
}

codex() {
  local sid=${AGTERM_SESSION_ID,,}
  [[ -z $sid ]] && { command codex "$@"; return; }

  # Every codex this function launches past the passthrough list gets these. The hook records a conversation only for a codex
  # whose environment carries CODEX_AGTERM_TAB, and the -c blanks it for that codex's own tool
  # commands, so a `codex exec` started inside the conversation records nothing. --no-daemon keeps
  # the hook in this codex process: a shared background server would run it with the environment
  # of whichever pane started that server.
  local -a own=(--no-daemon -c 'shell_environment_policy.set.CODEX_AGTERM_TAB=""')

  # agterm replays the argv the pane was running, which starts with `own`. Drop it, and the
  # `resume <id>` this function added after it, so the replay is decided again from the mapping
  # rather than passed through as an explicit resume.
  if [[ $1 == "${own[0]}" && $2 == "${own[1]}" && $3 == "${own[2]}" ]]; then
    shift 3
    [[ $1 == resume && $2 == ????????-????-????-????-???????????? ]] && shift 2
  fi

  local a
  for a in "$@"; do
    case $a in
      -h|--help|-V|--version|--remote|--remote=*|\
      agents|exec|e|review|login|logout|mcp|plugin|mcp-server|app-server|remote-control|app|completion|\
      update|doctor|sandbox|debug|apply|a|resume|queue|archive|delete|migrate-rollouts|migrate-nfs-db|\
      unarchive|fork|cloud|exec-server|features|help)
        command codex "$@"; return ;;
    esac
  done

  # `own` carries --no-daemon, and codex refuses the flag twice, so a typed one is dropped. Words
  # after `--` are prompt text, not flags, and pass through as typed.
  local -a args=()
  local prompt=0
  for a in "$@"; do
    [[ $a == -- ]] && prompt=1
    (( ! prompt )) && [[ $a == --no-daemon ]] && continue
    args+=("$a")
  done
  set -- "${args[@]}"

  local pin=codex rc
  (( $# )) && pin+=$(printf ' %q' "$@")
  _codex_resume_pin "$pin"
  _codex_resume_run "$sid" "$@"
  rc=$?
  _codex_resume_pin --clear
  return $rc
}

_codex_resume_run() {
  local sid=$1; shift                                         # `own` is codex()'s, by bash's dynamic scope
  local mapf=$HOME/.codex/agterm/$sid
  local cid=''; [[ -f $mapf ]] && cid=$(<"$mapf")
  cid=${cid%$'\r'}
  if [[ -n $cid ]]; then
    # zsh's ** and (N): globstar and nullglob, restored before codex runs
    local globopts; globopts=$(shopt -p globstar nullglob failglob)
    shopt -s globstar nullglob; shopt -u failglob
    local -a s=("$HOME"/.codex/sessions/**/rollout-*-"$cid".jsonl) roots=() z=()
    local rid=''
    if (( ${#s[@]} )); then
      rid=$(_codex_rollout_root_id "${s[0]}")
      [[ -n $rid ]] && roots=("$HOME"/.codex/sessions/**/rollout-*-"$rid".jsonl{,.zst})
    fi
    z=("$HOME"/.codex/sessions/**/rollout-*-"$cid".jsonl.zst)
    eval "$globopts"

    if [[ -n $rid ]] && (( ${#roots[@]} )); then
      [[ $rid != "$cid" ]] && printf '%s\n' "$rid" > "$mapf"
      CODEX_AGTERM_TAB=$sid command codex "${own[@]}" resume "$rid" "$@"; return
    fi
    # Codex can keep a rollout compressed, and its first line cannot be read without decompressing
    # it. When no plain rollout led to a root, a compressed one under the mapped id is resumed as
    # it is, without the child to root repair.
    if (( ${#z[@]} )); then
      CODEX_AGTERM_TAB=$sid command codex "${own[@]}" resume "$cid" "$@"; return
    fi
  fi

  CODEX_AGTERM_TAB=$sid command codex "${own[@]}" "$@"
}
