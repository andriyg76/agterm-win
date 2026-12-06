#!/usr/bin/env bash
# Cursor (Grok Build's Agents Window) status adapter agterm-server installs in ~/.cursor/hooks.json,
# agterm-cursor-status.ps1's twin. The argument is the hook's action: work, stop or end. Cursor has no
# permission-prompt event. Grok Build's terminal UI also runs this file; its camelCase payload is the Grok adapter's.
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

# the platform picks the parser: a Linux /usr/bin/plutil may be GNUstep's, which has no `-extract raw`
field() { # key path value, empty when absent or unparseable
  if [[ $OSTYPE == darwin* ]]; then
    if v=$(printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null); then printf '%s' "$v"; fi
  elif command -v jq >/dev/null 2>&1; then
    printf '%s' "$payload" | jq -r --arg p "$1" \
      'getpath($p | split(".") | map(tonumber? // .)) | . // empty' 2>/dev/null
  fi
}

# a plain text test, so a host without jq still tells the payloads apart
case "$payload" in *'"hookEventName"'*) exit 0 ;; esac

case "$action" in
  work) set -- active --blink ;;
  stop)
    # an aborted or failed loop ends the turn without a result to look at
    status=$(field status)
    if [ -z "$status" ] || [ "$status" = completed ]; then set -- completed --auto-reset; else set -- idle; fi
    ;;
  end) set -- idle ;;
  *) exit 0 ;;
esac

"$status_wrapper" "$@" >/dev/null 2>&1 || true
