#!/usr/bin/env bash
# Grok Build terminal UI status adapter agterm-server installs in ~/.grok/hooks, agterm-grok-status.ps1's twin. The
# argument is the hook's action: work, notify, stop or end. Grok also runs Claude Code's and Cursor's hook files,
# whose adapters stay silent on its camelCase payload, and this one stays silent on theirs.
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
case "$payload" in "" | *'"hookEventName"'*) ;; *) exit 0 ;; esac

case "$action" in
  work) set -- active --blink ;;
  notify)
    case "$(field notificationType) $(field type) $(field message)" in
      *[Pp]ermission* | *[Aa]pprov*) set -- blocked ;;
      *) exit 0 ;;
    esac
    ;;
  stop) set -- completed --auto-reset ;;
  end) set -- idle ;;
  *) exit 0 ;;
esac

"$status_wrapper" "$@" >/dev/null 2>&1 || true
