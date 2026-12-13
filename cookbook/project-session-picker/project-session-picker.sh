#!/usr/bin/env bash

set -o pipefail

AGTERMCTL=${AGTERMCTL:-agtermctl}
export AGTERMCTL
AGT_BIN_PATH=${AGT_BIN_PATH:-/opt/homebrew/bin:/usr/local/bin}
export PATH="$AGT_BIN_PATH:$PATH"
state_file="${XDG_STATE_HOME:-$HOME/.local/state}/agterm/project-session-picker.json"

agt() {
  local socket=${AGT_SOCKET:-${AGTERM_SOCKET:-}}
  if [[ -n $socket ]]; then
    "$AGTERMCTL" "$@" --socket "$socket"
  else
    "$AGTERMCTL" "$@"
  fi
}

record_origin() {
  local state_dir
  local temp_file
  state_dir=$(dirname "$state_file")
  mkdir -p "$state_dir" || return 1
  temp_file=$(mktemp "$state_dir/.project-session-picker.XXXXXX") || return 1
  if [[ -f $state_file ]]; then
    jq --arg session_id "$1" --arg project_dir "$2" '.[$session_id] = $project_dir' "$state_file" > "$temp_file" || {
      rm -f "$temp_file"
      return 1
    }
  else
    jq -n --arg session_id "$1" --arg project_dir "$2" '{($session_id): $project_dir}' > "$temp_file" || {
      rm -f "$temp_file"
      return 1
    }
  fi
  mv "$temp_file" "$state_file"
}

list_rows() {
  agt tree --json --window "$1" | jq -r '
    [.result.tree.workspaces[] as $workspace
      | $workspace.sessions[]
      | select(.cwd != null and .content != "page")
      | {id, name, cwd, workspace: $workspace.name, recency: (.lastSelectedAt // 0)}]
    | sort_by(-.recency)
    | .[]
    | "S:\(.id)|● \(.name | gsub("[|\\t\\r\\n]"; " "))  ·  \(.workspace | gsub("[|\\t\\r\\n]"; " "))  ·  \(.cwd | gsub("[|\\t\\r\\n]"; " "))"
  ' || return 1

  zoxide query -l | tr -d '\r' | jq -Rr '
    select(length > 0)
    | "D:\(. | @base64)|Folder  ·  \(. | gsub("[|\\t\\r\\n]"; " "))"
  '
}

# Windows builds of jq, zoxide and agtermctl may end lines with \r
if [[ ${1:-} == --list ]]; then
  list_rows "${2:-}" | tr -d '\r'
  exit
fi

window=${1:-}
[[ -n $window ]] || exit 1

script=$(realpath "$0")
export AGT_PROJECT_PICKER_SCRIPT=$script
export AGT_PROJECT_PICKER_WINDOW=$window

# tv runs --source-command in the shell $SHELL names, and on Windows falls back to PowerShell,
# which would not expand these variables
# shellcheck disable=SC2016 # expanded by tv's shell, not here
selection=$(SHELL=$BASH tv \
  --source-command 'bash "$AGT_PROJECT_PICKER_SCRIPT" --list "$AGT_PROJECT_PICKER_WINDOW"' \
  --source-display '{split:|:1}' \
  --source-output '{split:|:0}' \
  --no-sort) || exit 0
selection=${selection%$'\r'}

case $selection in
  S:*)
    agt session select --target "${selection#S:}" --window "$window"
    ;;
  D:*)
    project_dir=$(jq -nr --arg encoded "${selection#D:}" '$encoded | @base64d' | tr -d '\r') || exit 1
    [[ -d $project_dir ]] || exit 1
    origins='{}'
    if [[ -f $state_file ]]; then
      origins=$(cat "$state_file") || exit 1
    fi
    session_id=$(agt tree --json --window "$window" | jq -r --arg cwd "$project_dir" --argjson origins "$origins" '
      [.result.tree.workspaces[].sessions[]
        | select(.content != "page")
        | select(($origins[.id] // .cwd) == $cwd)]
      | max_by([(.lastSelectedAt // 0), .active])
      | .id // empty
    ' | tr -d '\r') || exit 1
    if [[ -z $session_id ]]; then
      # a zoxide.exe path is C:\... form, so take the basename on either separator
      project_name=${project_dir%[/\\]}
      project_name=${project_name##*[/\\]}
      session_id=$(agt session new --cwd "$project_dir" --workspace-name "$project_name" \
        --create-workspace --no-select --window "$window" | tr -d '\r') || exit 1
    fi
    record_origin "$session_id" "$project_dir" || printf '%s\n' 'Could not save the session origin' >&2
    agt session select --target "$session_id" --window "$window"
    ;;
esac
