#!/usr/bin/env bash
# claude-question-dialog: Claude Code's AskUserQuestion as an agterm question dialog.
#
# A PreToolUse hook (matcher AskUserQuestion). It reads the hook payload on stdin, asks each question in an
# `agtermctl ask` dialog over the pane Claude runs in, and prints the hook decision that answers the call, the same
# shape `agtermctl agent-question` prints for a paired phone. Anything else (Esc, Cancel, a timeout, an error, no
# agterm, a subagent, `claude -p`, a worker started by another agent, a question a paired phone holds) prints nothing
# and exits 0, so Claude asks the question itself in the terminal.
#
# Needs bash 3.2+, jq and agtermctl on PATH.

set -u
exec 3>&1 1>/dev/null 2>/dev/null # nothing reaches Claude but the decision, written to fd 3

ctl=${AGTERMCTL:-agtermctl}

[ -n "${AGTERM_SESSION_ID:-}" ] && [ -n "${AGTERM_PANE_ID:-}" ] || exit 0
# Claude Code sets cli only for the agent at a terminal; claude -p runs as sdk-cli
[ "${CLAUDE_CODE_ENTRYPOINT:-cli}" = cli ] || exit 0
command -v jq >/dev/null || exit 0
command -v "$ctl" >/dev/null || exit 0

# the nearest agent above this hook is Claude itself; another one further up means a worker some agent started, and a
# Claude started with -p/--print has nobody at its terminal
agents=' claude codex agy copilot kimi opencode pi gemini cursor-agent aider crush goose grok '
spawned_by_agent() {
	local pid=$PPID runs=0 prev='' name
	while [ "${pid:-0}" -gt 1 ] 2>/dev/null; do
		name=$(ps -o comm= -p "$pid" 2>/dev/null) || return 1
		name=${name##*/}
		name=${name%.exe}
		# npm installs run Claude as `node …/@anthropic-ai/claude-code/cli.js`
		case $name in node | bun) case $(ps -o args= -p "$pid" 2>/dev/null) in *[/\\]@anthropic-ai[/\\]claude-code[/\\]*) name=claude ;; esac ;; esac
		case $agents in
		*" $name "*)
			if [ "$name" != "$prev" ]; then
				runs=$((runs + 1))
				[ "$runs" -gt 1 ] && return 0
				claude_pid=$pid
				case " $(ps -o args= -p "$pid" 2>/dev/null) " in *" -p "* | *" --print "*) return 0 ;; esac
			fi
			;;
		esac
		prev=$name
		pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
	done
	return 1
}
claude_pid=''
spawned_by_agent && exit 0

# agterm's own `agtermctl agent-question` hook runs beside this one. It holds the question for a paired phone only while
# nobody is at the computer, and then keeps running until the phone answers; otherwise it is refused at once and exits.
# One under the same Claude that has run for two seconds means the phone has the question: a dialog left open would
# keep Claude waiting on this hook after the phone answered, so the dialog closes and the hook steps aside.
phone=''
[ -n "$claude_pid" ] && grep -qs 'agterm-phone:' "$HOME/.ssh/authorized_keys" && phone=1
held_for_phone() {
	local procs pid
	procs=$(ps -eo pid=,ppid=,etime=,args= 2>/dev/null) || return 1
	# etime is [[dd-]hh:]mm:ss; macOS ps has no etimes
	while read -r pid; do
		while [ "${pid:-0}" -gt 1 ] 2>/dev/null; do
			[ "$pid" = "$claude_pid" ] && return 0
			pid=$(awk -v p="$pid" '$1 == p { print $2; exit }' <<<"$procs")
		done
	done < <(awk '/agtermctl[^ ]* agent-question/ { n = split($3, t, /[-:]/); s = t[n] + 60 * t[n - 1]; if (n > 2) s += 3600 * t[n - 2]; if (n > 3) s += 86400 * t[1]; if (s >= 2) print $1 }' <<<"$procs")
	return 1
}

payload=$(cat) || exit 0
call=$(jq -ce '
	select(.hook_event_name == "PreToolUse" and .tool_name == "AskUserQuestion" and ((.agent_id // "") == ""))
	| .tool_input
	| select((.questions | type) == "array" and (.questions | length) >= 1 and (.questions | length) <= 4)
	| select(all(.questions[]; (.question | type) == "string" and (.options | type) == "array"
		and (.options | length) >= 1 and (.options | length) <= 50 and all(.options[]; (.label | type) == "string" and .label != "")))
' <<<"$payload") || exit 0

socket=()
[ -n "${AGTERM_SOCKET:-}" ] && socket=(--socket "$AGTERM_SOCKET")
# Claude reports itself working while its hooks run, so a dialog waiting in a session nobody looks at would go unseen
status() { "$ctl" session status "$1" --target "$AGTERM_SESSION_ID" --pane-id "$AGTERM_PANE_ID" ${socket[@]+"${socket[@]}"}; }

# ask sets reply. With a paired phone the dialog opens without blocking and is polled, so it can close when the phone
# takes the question, and when Claude ends the hook.
open_ask=''
cancel_ask() { [ -n "$open_ask" ] && "$ctl" ask cancel "$open_ask" ${socket[@]+"${socket[@]}"}; open_ask=''; }
trap 'cancel_ask; exit 0' TERM INT HUP
ask() {
	if [ -z "$phone" ]; then
		reply=$("$ctl" "$@")
		return
	fi
	open_ask=$("$ctl" "$@" --no-block | jq -r '.id // empty') && [ -n "$open_ask" ] || return 1
	while :; do
		# pending exits 1 with a result; no result at all means the socket is gone
		reply=$("$ctl" ask result "$open_ask" --json ${socket[@]+"${socket[@]}"})
		jq -e '.result' <<<"$reply" >/dev/null || { open_ask=''; return 1; }
		if ! jq -e '.result == "pending"' <<<"$reply" >/dev/null; then
			open_ask=''
			return 0
		fi
		if held_for_phone; then
			cancel_ask
			return 1
		fi
		sleep 1
	done
}

count=$(jq '.questions | length' <<<"$call")
answers='{}'
status blocked
for ((i = 0; i < count; i++)); do
	q=$(jq -c ".questions[$i]" <<<"$call")
	text=$(jq -r '.question' <<<"$q")
	header=$(jq -r '.header // ""' <<<"$q")
	multiple=$(jq -r '.multiSelect // false' <<<"$q")
	message="Claude Code"
	[ "$count" -gt 1 ] && message="Claude Code · $((i + 1)) of $count"
	[ -n "$header" ] && message="$message · $header"
	button='send=Send'
	[ $((i + 1)) -lt "$count" ] && button='send=Next'
	args=(ask "$text" --message "$message" --target "$AGTERM_SESSION_ID" --pane-id "$AGTERM_PANE_ID"
		--button "$button" --button cancel=Cancel --cancel cancel --other "Other" --json ${socket[@]+"${socket[@]}"})
	[ "$multiple" = true ] && args+=(--multiple)
	n=$(jq '.options | length' <<<"$q")
	for ((o = 0; o < n; o++)); do
		label=$(jq -r ".options[$o].label" <<<"$q")
		desc=$(jq -r ".options[$o].description // \"\"" <<<"$q")
		args+=(--choice "$o=$label")
		[ -n "$desc" ] && args+=(--choice-subtitle "$o=$desc")
	done
	answer=''
	for _ in 1 2; do
		ask "${args[@]}" || exit 0
		jq -e '.result == "answered" and .id == "send"' <<<"$reply" >/dev/null || exit 0
		answer=$(jq -r --argjson q "$q" '
			[(.selected // [])[] | tonumber | $q.options[.].label] + [(.text // empty)] | join(", ")' <<<"$reply") || exit 0
		[ -n "$answer" ] && break
		# Claude takes an empty answer as none; a checkbox list sent with nothing ticked is asked once more
		args[3]="$message · pick one or type an answer"
	done
	[ -n "$answer" ] || exit 0
	answers=$(jq -c --arg k "$text" --arg v "$answer" '. + {($k): $v}' <<<"$answers")
done

status active
jq -c --argjson answers "$answers" '
	{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: (. + {answers: $answers})}}
' <<<"$call" >&3
exit 0
