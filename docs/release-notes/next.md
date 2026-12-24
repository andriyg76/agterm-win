## New features

- **CSV and TSV files open in columns** (upstream #1339). A `.csv` or `.tsv` page, from a click or `session overlay open --text`,
  lines its columns up; the Columns button, `e` or `session overlay expand off` shows the file as written.
- **Links in a HUD open with Ctrl+click** (upstream #1307). A URL or a path in a HUD's text is a link, a cut one no longer
  opens the wrong place.
- **`session overlay open --file-drops`** lets a local web app you develop take dropped files, as in a browser.

## Fixes

- **`agtermctl session restore` no longer crashes agterm** on Windows. Pinning or clearing a pane's restore line closed
  agterm, and agterm-server for Windows, since 0.46.1, so a session-resume recipe crashed it the first time its agent
  started. A program started in the last five minutes before such a crash came back as a bare prompt in Re-run mode.
- **Large text, log and diff pages open in seconds, not minutes.** Escaping the text of a page took time that grew with
  the square of its size: a 4 MB log took about 45 seconds before it showed, a 4 MB diff two minutes; both take well
  under a second now.
- **Agent status hooks no longer time out on Windows** (#893). Each hook ran a PowerShell script that took one to three
  seconds, so Claude Code waited on them, and Codex, Copilot and Grok cut them off at 5 seconds and lost the status.
  The hooks now run `agtermctl agent-hook`, which only passes the event to agterm, and agterm decides
  the status; `%USERPROFILE%\.config\agterm\agent_hooks.conf` lists what each event sets and takes your changes and
  agents of your own from the next agent event. agterm rewrites its hook entries at the first launch; **Codex then asks you to approve its hooks
  again with `/hooks`** and runs none of agterm's until you do. **Update agterm-server on the same PC to 0.49.2 too**:
  installing an older server puts its PowerShell hooks back, which agterm replaces at its next launch, so Codex asks
  for `/hooks` approval again each time. Before going back to an older agterm, remove the entries that run
  `agtermctl agent-hook` or `agtermctl agent-question` from `%USERPROFILE%\.claude\settings.json`,
  `%USERPROFILE%\.codex\config.toml`, `%USERPROFILE%\.copilot\hooks\agterm-status.json`,
  `%USERPROFILE%\.gemini\config\hooks.json` and `%USERPROFILE%\.gemini\antigravity-cli\settings.json`,
  `%USERPROFILE%\.grok\hooks\agterm-status.json` and `%USERPROFILE%\.cursor\hooks.json`, or an older agterm keeps
  them and each prints an error at every agent event. Each file keeps a `.bak` copy from before the update.
  Cursor's command-line agent for Windows (2026.12.23) reports neither the end of a turn nor a request to run a
  command, so agterm shows no status for it rather than a working status that never ends; the other five agents work.
  `grok inspect` still lists errors for agterm's entries in `.cursor\hooks.json` while Grok's `cursor_hook_entries` is
  off, as it did before.
- **The iPhone app offers Close Session on a Windows PC** (#489). agterm for Windows now tells the phone that it closes
  sessions on request, as agterm-server already did, so the official app shows Close Session for this PC's sessions;
  a server window it relays offers none, since closing there is refused.
- **A finished agent's status on a server session stays until you leave it.** An agent's "done" mark reaching the
  session you had selected in an agterm-server window was cleared at once, even with the window minimized; it now stays
  until you move to another session, as on a local session. Clearing it here, by leaving the session or by typing, now
  clears it on the server as well, so the phone and other viewers stop showing it too. The same goes for a session
  attached from another PC.
- **Codex and agy status** (upstream #1320, #1321). A Codex answer whose question sits after a nested or `~~~` code
  block now shows as waiting for you rather than done, and an agy approval prompt shows as blocked rather than working:
  Install Agent Hooks also sets agy's status line, unless `settings.json` already has one of your own.
- **A long line stays whole when a session is shown again** (#883). Attaching to a running session, by reopening agterm
  with Live sessions or from a server window or a phone, replayed a line wider than the pane as one line per screen row,
  so the terminal could not reflow it and a long URL was cut at the wrap. zmx-win 1.0.1.7 (agterm's zmx patches 0014 and
  0015, upstream #1334) sends it whole to a client of the same width; a client of another width still gets one line per
  row. Sessions already running keep the old replay until they restart.
- **One login at a time for a server over ssh** (#864, agterm #1299). A server window opened every pane, stream and command
  with an ssh login of its own at once, so an SSH agent that asks for each one (1Password, Windows' ssh-agent with confirm
  keys, Pageant) showed up to nine prompts over each other and refused some. They now log in one after another, and a
  refusal stops the rest. WSL and docker servers need no login and open as before.
- **Installing agterm-server on a busy host no longer reports a false failure.** The installer gave the server ten seconds
  to answer and then said "agterm-server is not answering", though the server came up a moment later. It now waits up to
  thirty.
- **A split made on the server shows in an attached session** (attach-remote in CI). A split, or a session, that agterm-server
  creates can be announced a moment before it accepts a connection; its pane in a server window or an attached session then
  ended with "agterm: remote session is gone". It now connects again for up to about 10 seconds while the server still
  lists it, without taking the lead from another viewer.
- **A blinking agent status no longer slows agterm down** (#902). While a session's status blinked, every frame of the
  pulse, about 20 a second, drew the whole sidebar again: with 15 sessions that took 40% of the main thread on a test
  VM and delayed keys and output. Now a frame draws only the blinking glyph, 8 times less work there. The performance
  counters also time the sidebar's paints and rebuilds and give the main thread's stalls per second in the timeline.
- **A new session finds a program installed after agterm started** (#885). agterm gave every session the environment it was
  started with, so after installing Claude Code, say, `claude` was not found until agterm restarted. It now follows the
  user's and the machine's environment variables as they change; sessions already open keep theirs.
- **Install Agent Hooks sets up a CLI-only agy** (#884). agy creates no `~/.gemini/config`, so the installer took it for
  not installed. It now also looks for `~/.gemini/antigravity-cli` and creates the folder.
- **Codex status follows the main turn** (upstream #1350, #1363). A Codex subagent's events no longer turn a finished or
  waiting session back to working, a compaction in the middle of a turn keeps it working, and an open approval or question
  stays shown as waiting while you scroll up in Codex, after a structured question, and near the end of a long watch.
- **A server's HUD stays where it was posted** (#887, #888). A HUD an agent posts on agterm-server for its own pane
  (`session hud … --pane left`) is drawn over that pane in a server window or an attached session, where it was not drawn
  at all, and a HUD for a session you are not looking at no longer switches the window to that session.
- **The end-of-task-offer recipe's Clear works on Windows** (#849). Its agent pattern did not take `C:\…\claude.exe`,
  so Clear skipped the pane, and Git Bash turned the `/clear` it types into a Windows path. The pattern now also takes a
  backslash path and `.exe`, as do agent-reset's, backlog-picker's and claude-conversation-picker's, and the `/clear` call
  goes out with `MSYS_NO_PATHCONV=1`.
- **An idle Windows agterm-server stops starting zmx every second** (#894). It listed its panes with `zmx list` once a
  second even with no window connected and no session, about 57 process starts a minute, each one scanned by Defender.
  Now it lists every second only while a window or a phone shows it, every 3 s while a paired phone may take an agent's
  questions, every 15 s otherwise, and not at all without sessions; a pane that exits is still noticed at once.
- **Reopening a session from another host** (upstream d4f8e5954). Reopening a closed session attached from a Mac whose
  session has a hidden split asks that Mac to start the split, where the reopen waited 20 seconds and failed.
- **A session you end from here stays in Recent Closed.** Terminating a session attached from another host or a server
  left no entry when that host's notice that the session ended arrived before the close, as it did in every test run on Windows.
- **A file dropped on a HUD reaches the pane under it** (upstream 9da171275). A HUD lets clicks through to the pane, but
  a file dragged from Explorer onto it was lost; it now goes to the pane, as on a Mac.
- **`agtermctl tree --json` says since when a session has its status, and when it was last selected** (`statusSince`,
  `lastSelectedAt`), as on a Mac. Recipes that list recent or idle sessions, such as recent-projection, found none on Windows.
- **`agtermctl tree --json` says what each pane runs** (`foreground`, `splitForeground`, and `foregroundShell`,
  `splitForegroundShell` at a prompt), as on a Mac; it may be up to 2 seconds old. Recipes and the agent skill that look
  for a running program found none on Windows. WSL panes still report nothing.
- **Install Agent Hooks says what it did.** It named no agent and, when one step was left, only "Agent hooks incomplete. Check
  agterm-win.log". The dialog now lists the agents that have the hooks and each step left, with its reason.

## Infrastructure

- **The release finishes on its own again.** The release workflow puts its own commits on protected branches through
  pull requests, and a failure there no longer holds back winget and Chocolatey.

## Store

What's new since 0.49.1

New
- CSV and TSV files open in lined-up columns.
- Links in a HUD open with Ctrl+click.

Fixes
- The phone can close sessions of this PC.
- Codex and Antigravity show their status correctly: code blocks no longer confuse it, and a waiting approval shows as blocked.
- Long wrapped lines come back whole after a session is attached again.
- A server over ssh asks an SSH agent for one login at a time.
- Installing agterm-server on a busy Linux host waits long enough for it to start.
- A split made on a server shows up in a window attached to it.
- A blinking agent status no longer slows agterm down.
- A HUD from a server shows over its pane and no longer switches the session you are looking at.
- A session attached from another host reopens even with a hidden split.
- A session attached from another host and ended from here can be reopened from Recent Closed.
- A new session finds a program installed while agterm was running.
- A completed agent in a server window keeps its mark until you leave the session.
- An idle Windows server no longer starts a process every second.
