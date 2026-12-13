#!/usr/bin/env bash
# Sourced, not executed: paste this function into ~/.bashrc, or source this file from there.
# bash port of claude-resume.zsh. See README.md.

# Claude Code: per-agterm-tab session resume.
# Binds each tab's Claude Code session id to the tab's own uuid (AGTERM_SESSION_ID),
# so restoring the terminal resumes that tab's own conversation instead of starting fresh.
# Requires: agterm (exports AGTERM_SESSION_ID, restores running commands) + bash 4.4+.

# A CLAUDE_CONFIG_DIR written as C:\... (Git Bash) is globbed in its /c/... form; the raw value is
# what gets passed on and remembered.
_claude_resume_fs_path() {
  if [[ $1 == [A-Za-z]:[\\/]* ]] && command -v cygpath >/dev/null 2>&1; then
    cygpath -u -- "$1"
  else
    printf '%s\n' "$1"
  fi
}

# agterm-win replays a captured argv by the program's Windows path, which no function catches, so
# under Git Bash the pane's restore line is pinned to the bare command while it runs.
_claude_resume_pin() {
  [[ $OSTYPE == msys* || $OSTYPE == cygwin* ]] || return 0
  local AGTERMCTL=${AGTERMCTL:-agtermctl}
  local -a where=(--target "$AGTERM_SESSION_ID")
  [[ -n ${AGTERM_PANE_ID:-} ]] && where+=(--pane-id "$AGTERM_PANE_ID")
  [[ -n ${AGTERM_SOCKET:-} ]] && where+=(--socket "$AGTERM_SOCKET")
  "$AGTERMCTL" session restore "$@" "${where[@]}" >/dev/null 2>&1 || true
}

claude() {
  local sid=${AGTERM_SESSION_ID,,}
  [[ -z $sid ]] && { command claude "$@"; return; }             # not in an agterm tab -> passthrough
  local compact=${sid//-/}
  if [[ ${#sid} != 36 || $sid != ????????-????-????-????-???????????? ||
    ${#compact} != 32 || $compact == *[^0123456789abcdef]* ]]; then
    command claude "$@"; return                                 # malformed tab id -> do not use it in a path
  fi

  local replay=${2,,}
  if [[ ( $1 == --session-id || $1 == -r || $1 == --resume ) && ${#replay} == 36 &&
    ${replay:0:28} == "${sid:0:28}" && ${replay:28} != *[^0123456789abcdef]* ]]; then
    shift 2                                                      # restore replayed our own flag -> re-decide below
  else
    local a
    for a in "$@"; do                                           # user steering a session/subcommand/headless?
      case $a in
        -r|--resume|--session-id|--resume=*|--session-id=*|-r=*|-c|--continue|-p|--print|--bg|--background|-v|--version|-h|--help|agents|attach|auth|auto-mode|config|doctor|gateway|import|install|logs|mcp|migrate-installer|plugin|plugins|purge|respawn|rm|setup-token|stop|kill|ultrareview|update|upgrade)
          command claude "$@"; return ;;                        # -> hand off untouched
      esac
    done
  fi

  # The account. CLAUDE_CONFIG_DIR names it for a launch the user typed, but agterm replays a
  # pane's argv and not its environment, so the variable is gone from a restored launch and the
  # tab would look for its conversation under the default account. The remembered directory is
  # consulted only when the default account holds nothing for this tab, so it never takes a
  # working default-account resume away.
  local default=$HOME/.claude
  local memo=${XDG_STATE_HOME:-$HOME/.local/state}/agterm-claude-resume/$sid
  local -a roots=("${CLAUDE_CONFIG_DIR:-$default}")
  if [[ -z ${CLAUDE_CONFIG_DIR:-} && -r $memo ]]; then
    local remembered=
    IFS= read -r remembered < "$memo"
    remembered=${remembered%$'\r'}
    [[ -n $remembered && $remembered != "${roots[0]}" &&
      -d $(_claude_resume_fs_path "$remembered")/projects ]] && roots+=("$remembered")
  fi

  local root dir candidate action tail transcript line found other generation
  local bridge_re='"bridgeSessionId":"[^"]+"' seq_re='"lastSequenceNum":[0-9]+'
  local -a transcripts
  local pick_root='' pick_candidate='' pick_action=''
  local globopts; globopts=$(shopt -p nullglob failglob)       # zsh's (N) qualifier, function-scoped
  shopt -s nullglob; shopt -u failglob
  for root in "${roots[@]}"; do
    dir=$(_claude_resume_fs_path "$root")
    generation=0
    candidate='' action=''
    while (( generation <= 64 )); do
      candidate=$sid
      if (( generation )); then
        printf -v tail '%08x' $(( (16#${sid:28} + generation) & 0xffffffff ))
        candidate=${sid:0:28}$tail
      fi

      transcripts=("$dir"/projects/*/"$candidate".jsonl)
      if (( ! ${#transcripts[@]} )); then
        action=--session-id
        break
      fi

      for transcript in "${transcripts[@]}"; do
        found=0 other=0
        while IFS= read -r line || [[ -n $line ]]; do
          line=${line%$'\r'}
          [[ -z $line ]] && continue
          found=1
          if [[ $line != '{"type":"bridge-session"'* ||
            $line != *'"sessionId":"'"$candidate"'"'* || $line != *\} ]] ||
            ! [[ $line =~ $bridge_re ]] ||
            ! [[ $line =~ $seq_re ]]; then
            other=1
            break
          fi
        done < "$transcript"
        (( other || ! found )) && { action=--resume; break; }
      done
      [[ $action == --resume ]] && break
      generation=$(( generation + 1 ))                          # metadata-only transcript -> leave it intact
    done
    [[ -z $action ]] && action=--session-id                     # ran out of generations
    if [[ -z $pick_action ]]; then
      pick_root=$root pick_candidate=$candidate pick_action=$action   # the effective account decides by default
    fi
    [[ $action == --resume ]] && { pick_root=$root pick_candidate=$candidate pick_action=$action; break; }
  done
  eval "$globopts"

  if [[ -n ${CLAUDE_CONFIG_DIR:-} && $(_claude_resume_fs_path "$CLAUDE_CONFIG_DIR") != "$default" ]]; then
    mkdir -p "${memo%/*}" 2>/dev/null && printf '%s\n' "$CLAUDE_CONFIG_DIR" > "$memo" 2>/dev/null
  fi

  # Claude Code reads a set CLAUDE_CONFIG_DIR as a separate account even when it names the default
  # directory, so a launch that did not carry one keeps it unset unless the memo's account was
  # picked. A launch the user prefixed already has it in the environment.
  local pin=claude rc
  (( $# )) && pin+=$(printf ' %q' "$@")
  _claude_resume_pin "$pin"
  if [[ -z ${CLAUDE_CONFIG_DIR:-} && $pick_root != "$default" ]]; then
    CLAUDE_CONFIG_DIR=$pick_root command claude "$pick_action" "$pick_candidate" "$@"
  else
    command claude "$pick_action" "$pick_candidate" "$@"
  fi
  rc=$?
  _claude_resume_pin --clear
  return $rc
}
