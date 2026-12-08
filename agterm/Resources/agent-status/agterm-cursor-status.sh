#!/usr/bin/env bash
# Cursor (Grok Build's Agents Window) status adapter agterm-server installs in ~/.cursor/hooks.json,
# agterm-cursor-status.ps1's twin. The argument is the hook's action: prompt, work, thought, stop or end.
# Cursor has no permission-prompt event. Grok Build's terminal UI also runs this file; its camelCase payload
# is the Grok adapter's. The session name and the info line need jq; without it only the status is reported.
set -u

action=${1:-}

# drained on every action, so the agent never writes into a closed pipe; bash 3.2's read returns 1 at
# EOF and on timeout alike, so the payload is tested, not the status
payload=
[ -t 0 ] || IFS= read -r -d '' -t 2 payload || true

[ -n "${AGTERM_SESSION_ID:-}" ] || exit 0

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
status_wrapper=${AGTERM_STATUS_WRAPPER:-"$script_dir/agterm-agent-status.sh"}

. "$script_dir/agent-owner.sh"
spawned_by_agent && exit 0

# a plain text test, so a host without jq still tells the payloads apart
case "$payload" in *'"hookEventName"'*) exit 0 ;; esac

have_jq() { command -v jq >/dev/null 2>&1; }

# the platform picks the parser: a Linux /usr/bin/plutil may be GNUstep's, which has no `-extract raw`
field() { # key path value, empty when absent or unparseable
  if [[ $OSTYPE == darwin* ]]; then
    if v=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null); then printf '%s' "$v"; fi
  elif have_jq; then
    printf '%s' "$payload" | jq -r --arg p "$1" \
      'getpath($p | split(".") | map(tonumber? // .)) | . // empty' 2>/dev/null
  fi
}

# one line agterm accepts: control characters and line breaks become spaces, runs of space collapse, and past
# $1 characters it is cut and ends in an ellipsis
one_line() { # limit field
  printf '%s' "$payload" | jq -r --argjson n "$1" --arg f "$2" '
    (.[$f] // "") | tostring | gsub("[\\p{Cc}\u2028\u2029]"; " ") | gsub("\\s+"; " ")
    | sub("^ "; "") | sub(" $"; "") | if length > $n then (.[:$n] | sub(" $"; "")) + "\u2026" else . end' 2>/dev/null
}

ctl() { # agtermctl ARGS... addressed to this session, the target and socket ahead of a `--` that ends the options
  local target=(--target "$AGTERM_SESSION_ID") args=() arg placed=
  [ -n "${AGTERM_SOCKET:-}" ] && target+=(--socket "$AGTERM_SOCKET")
  for arg in "$@"; do
    if [ "$arg" = -- ] && [ -z "$placed" ]; then args+=("${target[@]}"); placed=1; fi
    args+=("$arg")
  done
  [ -n "$placed" ] || args+=("${target[@]}")
  "${AGTERMCTL:-agtermctl}" "${args[@]}" >/dev/null 2>&1 || true
}

prefix='Cursor: '
case "$action" in
  prompt)
    "$status_wrapper" active --blink >/dev/null 2>&1 || true
    have_jq || exit 0
    prompt=$(one_line 48 prompt)
    [ -n "$prompt" ] || exit 0
    socket=()
    [ -n "${AGTERM_SOCKET:-}" ] && socket=(--socket "$AGTERM_SOCKET")
    read_ctl() { "${AGTERMCTL:-agtermctl}" "$@" --json "${socket[@]+"${socket[@]}"}" 2>/dev/null; }
    pick() { jq -c --arg id "$AGTERM_SESSION_ID" 'first(.. | objects | select(.id == $id and has("name")))' 2>/dev/null; }
    # the frontmost window's tree first, then each window's
    node=$(read_ctl tree | pick)
    if [ -z "$node" ]; then
      for window in $(read_ctl window list | jq -r '.result.windows[]?.id' 2>/dev/null); do
        node=$(read_ctl tree --window "$window" | pick)
        [ -n "$node" ] && break
      done
    fi
    [ -n "$node" ] || exit 0
    # a name the user gave is theirs: only an automatic name or one this adapter set follows the prompt
    follows=$(printf '%s' "$node" | jq -r --arg prefix "$prefix" '
      def leaf: sub("[/\\\\]+$"; "") | (split("/") | last | split("\\") | last) as $l | if $l == "" then "/" else $l end;
      . as $s
      | [($s.title // "" | gsub("^\\s+|\\s+$"; "")), (if ($s.cwd // "") == "" then "~" else ($s.cwd | leaf) end),
         (if ($s.splitCwd // "") == "" then "" else ($s.splitCwd | leaf) end)] as $auto
      | ($s.name | startswith($prefix)) or any($auto[]; . != "" and . == $s.name)' 2>/dev/null)
    [ "$follows" = true ] && ctl session rename -- "$prefix$prompt"
    ;;
  thought)
    have_jq || exit 0
    text=$(one_line 120 text)
    [ -n "$text" ] && ctl session info --hide-after 120 -- "$text"
    ;;
  work) "$status_wrapper" active --blink >/dev/null 2>&1 || true ;;
  stop | end)
    if [ "$action" = end ]; then
      set -- idle
    else
      # an aborted or failed loop ends the turn without a result to look at
      status=$(field status)
      if [ -z "$status" ] || [ "$status" = completed ]; then set -- completed --auto-reset; else set -- idle; fi
    fi
    "$status_wrapper" "$@" >/dev/null 2>&1 || true
    # the thought line describes a turn that is over
    ctl session info --clear
    ;;
esac
exit 0
