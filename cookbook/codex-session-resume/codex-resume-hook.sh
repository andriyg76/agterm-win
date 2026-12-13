#!/usr/bin/env bash
# Codex SessionStart hook for codex-session-resume: record which conversation this agterm tab shows.
# bash port of codex-resume-hook.zsh.
#
# Codex runs it at a conversation's first turn, with the event as JSON on stdin, and again after
# /clear starts another conversation in the same codex, so the mapping follows what the tab shows. It acts only when CODEX_AGTERM_TAB is set. The codex function sets it for the
# codex it starts and blanks it for that codex's tool commands, so every other codex on the machine,
# such as a `codex exec` another agent runs in the same tab, leaves the mapping alone.
export LC_ALL=C

tab=${CODEX_AGTERM_TAB-}
[[ -z $tab ]] && exit 0
# The tab id names a file, so anything but a lowercase UUID is refused rather than written.
uuid='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
if [[ ! $tab =~ ^${uuid}$ ]]; then
  printf '%s\n' "codex-resume-hook: CODEX_AGTERM_TAB is not a tab id: $tab" >&2
  exit 1
fi

event=$(cat)
# Codex's background memory session fires SessionStart in the same codex process, with a
# transcript_path of null and a session id that has no rollout. Recording it would point the tab
# at a conversation the next codex cannot resume, so an event without a transcript is skipped.
transcript_re='"transcript_path"[[:space:]]*:[[:space:]]*"[^"]'
if [[ ! $event =~ $transcript_re ]]; then
  exit 0
fi
# The first `"session_id": "<uuid>"` pair in the event, whitespace around the colon allowed.
session_re='"session_id"[[:space:]]*:[[:space:]]*"('$uuid')"'
if [[ ! $event =~ $session_re ]]; then
  printf '%s\n' "codex-resume-hook: no session id in the SessionStart event" >&2
  exit 1
fi
id=${BASH_REMATCH[1]}

mapf=$HOME/.codex/agterm/$tab
mkdir -p "${mapf%/*}" && printf '%s\n' "$id" > "$mapf.tmp" && mv -f "$mapf.tmp" "$mapf"
