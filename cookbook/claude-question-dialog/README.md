# Claude question dialog

Claude Code's multiple-choice questions open as an agterm question dialog over its pane, and the answer goes back to Claude.

Author: [@agushuley](https://github.com/agushuley)

## What it does

When Claude asks you something with its AskUserQuestion tool ("Which colour theme?", with options), a PreToolUse hook catches the call and shows each question in an `agtermctl ask` dialog anchored to the pane Claude runs in:

- one radio list per question, the options' descriptions under their labels, checkboxes for a multi-select question;
- an **Other** line for your own answer, typed straight into the dialog;
- **Next** between several questions and **Send** on the last one;
- **Cancel** or Esc hands the question back: Claude then asks it in the terminal as it always does.

Claude receives the answers exactly as if you had picked them in its own prompt: the chosen labels, comma-separated for several, or the text you typed.

## Requirements

- agterm 0.45.1 or later (agterm-win: any release since then), for `agtermctl ask` choice lists with an `--other` line.
- Claude Code with the AskUserQuestion tool.
- `agtermctl` on the `PATH` Claude Code hands its hooks, or `AGTERMCTL` set to its full path.
- macOS, Linux, WSL or Git Bash: bash 3.2 or later and `jq`. Windows: Windows PowerShell 5.1, nothing else.
- Python 3.8 or later only to run `test_claude_question_dialog.py`.

## Setup

Copy the script for your shell somewhere stable:

```sh
mkdir -p ~/.claude/hooks
cp claude-question-dialog.sh ~/.claude/hooks/
chmod +x ~/.claude/hooks/claude-question-dialog.sh
```

On Windows, copy `claude-question-dialog.ps1` to `%USERPROFILE%\.claude\hooks\`.

Register it in `~/.claude/settings.json` (or a project's `.claude/settings.json`), next to whatever `PreToolUse` already holds:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "AskUserQuestion",
        "hooks": [{ "type": "command", "command": "~/.claude/hooks/claude-question-dialog.sh", "timeout": 3600 }]
      }
    ]
  }
}
```

On Windows the command is `powershell -NoProfile -ExecutionPolicy Bypass -File C:/Users/<you>/.claude/hooks/claude-question-dialog.ps1`.

The `timeout` is how long the dialog may wait for you, in seconds. Claude Code's default of 60 would close it under a person still reading; an hour lets the dialog wait as long as Claude itself would.

Keep agterm's own **Help ▸ Install Agent Hooks…** entry for AskUserQuestion (`agtermctl agent-question`): it serves a paired phone, and the recipe steps aside while it does (see Limits).

## Usage

Ask Claude for something it has to decide with you, for example `Pick a colour theme for my site, ask me first`. The dialog opens over Claude's pane; arrows move the highlight, Space picks the highlighted option, Return sends, Esc gives the question back to the terminal.

A question in a session you are not looking at waits hidden until you select it. The hook marks the session blocked while its dialog waits, so the sidebar shows it and attention navigation finds it, and marks it active again once you send.

## How it works

The hook reads the PreToolUse payload, builds one `agtermctl ask --choice … --other Other` call per question with `--target "$AGTERM_SESSION_ID" --pane-id "$AGTERM_PANE_ID"`, and answers Claude with `permissionDecision: "allow"` and `updatedInput` carrying the original questions plus an `answers` map from question text to answer, the same reply agterm's phone path gives. Claude then shows "Answered Claude's questions" and goes on.

- **Silence is the fallback.** Any outcome other than a Send (Esc, Cancel, a closed socket, a missing `jq` or `agtermctl`, a payload it does not recognise) prints nothing and exits 0, which leaves the question to Claude's own prompt. The hook never denies the tool.
- **Empty multi-select.** Claude reads an empty answer as no answer, so a checkbox list sent with nothing ticked is asked once more, and a second empty send hands the question back.
- **Who is asking.** A subagent's call (`agent_id` set), a Claude started with `-p`/`--print`, and a Claude running as a worker under another agent are left alone: nobody watches those panes. The hook walks its parent processes: the first agent above it is Claude, a second one means a worker.
- **Status.** Claude reports itself working while its hooks run, so the hook sets `session status blocked` for its own pane before the first dialog and `active` after Send; after a Cancel the status stays blocked while Claude asks in the terminal.
- **The socket.** `agtermctl` does not read `AGTERM_SOCKET` itself, so the hook passes it as `--socket`.
- **Windows encoding.** The PowerShell script reads the payload as UTF-8 bytes and writes the decision the same way; a PowerShell pipe would re-encode a non-ASCII question.

## Limits

- With a paired iPhone, agterm holds Claude's question for the phone while nobody is at the computer (screen locked or off, or no input for the phone's idle time), and its `agtermctl agent-question` hook keeps running until the phone answers. The recipe then opens its dialog without blocking and checks every second for that process under the same Claude; once it has run for two seconds, the dialog closes and the hook steps aside, so Claude takes the phone's answer. A question asked while you are at the computer opens the dialog as usual.
- When you come back while the phone holds a question, agterm hands it back and Claude asks it in the terminal, not in the dialog.
- The dialog shows text only: an option with a `preview` is shown without it.
- One question at a time, in order; there is no going back to an earlier one from the dialog. Cancel and answer in the terminal to change one.
- On Windows a hook Claude ends at its `timeout` cannot close its dialog; with the hour-long timeout above that needs a question left unanswered for an hour.
- The worker check reads process names, so an agent started under a renamed binary counts as a plain shell.
