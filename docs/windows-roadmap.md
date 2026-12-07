# agterm-win roadmap

Where agterm-win stands, what comes next, and how it should reach users.
Every item follows upstream agterm's behavior; see the [upstream parity rule](../AGENTS.md).

## What sets it apart

- **Wire-compatible with agterm.** The model, control protocol and `agtermctl` come from the shared `agtermCore`, so scripts, agent status hooks and the agent skill target one API on macOS, Linux and Windows.
- **WSL as the default remote.** Coding agents on Windows mostly run in WSL. agterm-win starts and installs agterm-server in a distribution from the sidebar, and those sessions keep running when the app closes.
- **agterm-server of the same release.** Each agterm-win release builds agterm-server from its own commit and ships it beside the installers. The installer carries the sha256 the release built, and the release commits `SERVER_RELEASE` so development builds install that server too.
- **zmx on Windows.** [zmx-win](https://github.com/andriyg76/zmx-win) gives local Windows shells persistent sessions, the same daemon upstream uses for Live sessions on macOS.

## Shipped

- Native Win32 app for x64 and ARM64 with workspaces, sessions, splits, scratch, palettes, pick and ask dialogs, keymap and settings.
- Launch profiles: Windows PowerShell, PowerShell 7, Command Prompt, Git Bash, WSL distributions, and user profiles in `profiles.properties`.
- WSL agterm-server: start, install and attach from the sidebar, with each session's split and scratch. A server of another version is replaced only as Settings ▸ General ▸ A remote's agterm-server differs says (`server updates`): ask (the default), always replace, or update older.
- Named windows as on macOS: a window library in `windows.json`, local windows with their own trees, and a window per agterm-server. `window resize`, `move`, `zoom` (maximize) and `minimize` drive them in points on the window's monitor, read back as `window list`'s `geometry`, `zoomed` and `minimized`.
- Programs set the clipboard over OSC 52, OSC 1337 Copy and OSC 5522, under Settings ▸ General ▸ Programs may set the clipboard (Allow by default, Ask first, Never); `agtermctl clipboard set` works in a Live pane.
- File ▸ Reset Live Sessions… and `agtermctl zmx reset --force` recreate Live sessions whose zmx daemon predates the last zmx update: agterm-win quits, reopens itself, and kills those daemons before the sessions attach again; `tree` and `zmx list` report `liveReset`.
- Settings ▸ General ▸ Restore sessions ▸ Re-run commands: a clean quit, or `agtermctl restore capture`, saves what each PowerShell, cmd or Git Bash pane runs, and the next launch runs it again unless `restore-denylist.conf` names it; `restore clear` forgets it, and `session restore` pins a pane's own line instead. In Live sessions a clean quit saves the same, and a pane whose daemon did not survive runs it again.
- Help ▸ Check for Updates… and `agtermctl update check`: the second launch asks whether to check daily; a scheduled find shows the title bar's update button. The dialog offers the install channel's way to update (Store install, the setup.exe wizard, the winget or choco command, or the release page), Remind Me Later and Skip This Version; `version` reports `updates` with the install `channel`. About names the install channel (or a development build) and links that channel's page (Microsoft Store, winget, Chocolatey, or this version's GitHub release for the installer and the portable zip); a development build has no such link. While a find waits, About names it and its Update button brings up the update dialog.
- Settings ▸ Interface: show or hide the title bar's session name, agent context, sidebar toggle and action buttons and the sidebar footer's buttons (the overlay toggle starts hidden, as on macOS), choose when the sidebar shows session info lines, size the quick terminal, and pick the dialog style: classic cards or terminal asks over the window (#311).
- Settings ▸ Appearance ▸ Sidebar density: Default or Compact rows and indent, every window at once (`agtermctl sidebar density`, `tree`'s `sidebarDensity`).
- Menus, the sidebar, dialogs and palettes follow the selected theme, light or dark; Settings ▸ Appearance ▸ Always dark terminal and title bar keeps the terminal, title bar, frame and sidebar footer dark under a light theme (`agtermctl theme set --always-dark on|off`, `theme list`'s `alwaysDark`).
- High Contrast: while a contrast theme is on, the sidebar, title bar, dialogs, Settings and palettes draw in its system colors, and follow it turning on or off while agterm runs.
- Windows 11 22H2 and later: dialogs and Settings' section list sit on the Mica backdrop; a dialog with a text field, Windows 10 and High Contrast keep the solid fill.
- Settings ▸ Agent Status: each state's glyph color and shape, which keystroke resets a glyph (first key, Enter, or never), whether attention navigation stops on active sessions, and Reset to defaults.
- `ghostty.conf` next to `keymap.conf`: its theme, font, size and color keys apply wherever Settings ▸ Appearance keeps the default; File ▸ Settings ▸ Edit ghostty.conf… and Reload Config (also `agtermctl config reload`) report any other key, and Settings ▸ General ▸ Use my global Ghostty config folds in `~/.config/ghostty/config`.
- `hooks.conf` next to `keymap.conf`: each `on <kind> <command line>` runs under `cmd.exe /d /s /c` with the event as JSON on stdin and the `AGT_*` variables, as macOS runs `/bin/sh -c`; File ▸ Settings ▸ Edit Hooks… writes the commented starter, and Reload Hooks, Settings ▸ Key Mapping ▸ Hooks ▸ Reload and `agtermctl hooks reload` apply an edit, with `hooks list` reading it back.
- Settings ▸ General ▸ Open links in: a Ctrl+clicked web link opens in the browser or as the session's page overlay at full size, 95%, 75% or 50% (`agtermctl browser links`, `tree`'s `linkOpenMode`); Ctrl+Shift+click keeps the browser.
- A Live pane attaches with explicit leadership, as on macOS: while another client (a Mac attached over ssh) leads its daemon, the pane shows a cover, and a key, a click or `agtermctl session lead` takes the lead back; `tree` reads each pane's `lead`. A covered pane refuses `session type`, paste, copy, select-all and search, because zmx-win has no `zmx type` for the Mac's route through the daemon.
- A `--persistent` URL page keeps its login in a saved WebView2 profile; every other page runs InPrivate, so nothing it stores outlives it. `agtermctl browser clear` empties the saved profile, and refuses while a persistent page is open, as on macOS.
- `keymap.conf` `command` lines run under `cmd.exe /d /s /c` with the session's `{AGT_X}` tokens and `AGT_*` variables, as macOS runs `/bin/sh -c`: from their chord, Navigate ▸ Custom Commands (Ctrl+Shift+O), the command palette, the title-bar Custom Commands button (Settings ▸ Interface) and `agtermctl keymap run`.
- Settings ▸ Key Mapping: select one installed keyboard layout while agterm is active, either locked (Lock) or left to a manual switch until agterm loses focus (Switch on focus), move `keymap.conf` and its neighbours to another folder (applied on Save), and read the keymap's problems with Reload.
- Attention navigation (Ctrl+Alt+Up/Down) through blocked and completed sessions, Mark for Attention on an idle row, Clear Status (File menu, palette, and a row with a status), and the title-bar attention indicator (Settings ▸ Notifications, off by default).
- `session hud` progress panels over local and server sessions, session-wide or on one pane, with `--hide-after` and the `hud` read-back in `tree`.
- PDF pages (`session overlay open --pdf FILE`, and `page.pdf` from an agterm-server session) show in WebView2's PDF viewer with page scripts off, because that viewer otherwise runs the file's JavaScript; Esc closes one, Open in Browser is refused, and a file without the `%PDF-` header is refused (#405).
- `session overlay open --html|--url|--image|--markdown-file|--text-file|--pdf` on a server session shows the page in this window from Windows' own files, as a Mac shows one over a remote window's session; the server never sees it (#228).
- A page overlay answers its caller as on macOS: the open reply's `pageID`, `session overlay submit --value`, and `session overlay result --page`, which `overlay open --block` waits on.
- `session overlay open --page|--companion` makes sidebar rows that show a page and run no shell, as on macOS; they are saved and reopened with the window. A server's page rows and `session.companion.page.attach` wait for page serving (#331).
- `session background image|text|color|clear [--pane]` draws under the cells with the Mac's fit, anchors, repeat and opacity; Windows' Direct2D renderer draws it itself, as there is no libghostty `background-image` config to emit.
- A Mac attaches to agterm-win's Live sessions (#331): `agtermctl zmx tree` lists them, and `agterm-ssh.exe`, set as Windows OpenSSH's DefaultShell, runs the lines an unchanged upstream Mac sends, which `cmd.exe` cannot (a key's forced command is not enough, since OpenSSH_for_Windows 9.5 gives every multiplexed session the first one's command). The Mac mirrors an agterm-win window through `catalog subscribe`, and a session's status, context, info, notify, HUD and mail through `zmx present`. While the Mac leads a session's pane, that session's program overlays, asks, picks and pages go to the Mac; an overlay's program still runs on Windows, started by `agtermctl session overlay run-job` over the Mac's ssh session, in a job object a cancel ends. The site's Remote sessions ▸ Set up a Windows PC documents the setup, sshd's DefaultShell included, which the installer leaves to the user because it applies to the whole PC. A screencast follows (#386).
- Duplicate Session and Duplicate as Companion, locally and in a server window, with `session duplicate [--companion]`.
- Detach in a server window, as on macOS: closing a server session or deleting its workspace offers Detach (hide it here, keep it running), Terminate or Cancel; File ▸ Detached Sessions… brings one back, and `session detach|reattach` and `workspace detach|reattach` script it, read back as `window list`'s `remote.detachedSessions` (#73).
- The recent-session switcher, as on macOS: hold Ctrl and press Tab to walk the window's recent sessions, release to select, Esc to cancel; the title bar's recent-sessions button (Settings ▸ Interface) lists them in a menu.
- File ▸ New Remote Session… and Open Remote Window…, as on macOS: a picker of the `remote.properties` remotes, then `session.remote.new` in the workspace current when the item was chosen, or `window.remote.open`. A Mac host's window picker waits for ssh hosts.
- File ▸ Attach Remote… (Ctrl+Shift+R) and `zmx tree|attach HOST`, as on macOS: a `remote.properties` remote's session, with its companions when it is top-level, attaches as a local row whose panes run `zmx attach` there. Status and asks from the remote, actions sent back to it, Remote Sessions in Open Recent and page companions follow (#380); `remotes.conf` ssh hosts join with the remote hosts work.
- File ▸ Attach Remote Attention… (Ctrl+Alt+Shift+R), as on macOS (upstream #1143): the same host pick, then only the sessions reporting a status, blocked, active and completed in that order; a companion keeps its parent's name. A picker taken by something else during the wait is reported under the action's name (#404).
- Recent closed items: File ▸ Open Recent, Reopen Last Closed Item, and undo of a local close within its grace period, with `recent.*` and `session.undo`.
- `agtermctl` with the upstream control protocol, agent status for Claude Code, Codex, GitHub Copilot CLI, Antigravity CLI, Grok Build and Cursor (Grok Build's Agents Window; temporary, #395); `agtermctl agent kit` hands any other agent the skill, the status-hook contract and a rules snippet (hooks give up after 5 s; an interrupted Claude Code turn goes idle once Claude Code 2.1.101 or later is on PATH, the hook added at the next launch after an upgrade; `AGTERM_CLAUDE_IGNORE_SHELLS` and `AGTERM_AGY_IGNORE_BACKGROUND` as upstream), and `msg` between panes. `session copy`, `select-all`, `paste` (also `--stdin`), `search` and `surface cursor` drive a pane's selection, clipboard paste, scrollback search and cursor column as on macOS; the Windows paste carries text only.
- Distribution: Microsoft Store, GitHub Releases installer and portable ZIP.

## Next

- **Remote hosts over ssh.** Reach `remotes.conf` hosts (another Mac in Live sessions mode, a Linux agterm-server) through WSL OpenSSH first, then Windows OpenSSH and plink. Design: [backlog note](backlog/agterm-win-remote-hosts-over-ssh.md).
- **Package managers.** Chocolatey `agterm-win` is in moderation; submit the winget manifest that `scripts\package-managers.ps1` renders.
- **Code signing.** Sign the GitHub installer through SignPath Foundation, as the [packaging guide](../agterm-windows/packaging/README.md#code-signing-policy) describes, so SmartScreen stops warning.
- **WSL lifetime.** Confirm whether a distribution, and its sessions, stops after agterm-win quits. Analysis: [backlog note](backlog/wsl-distribution-may-stop-when-agterm-win-quits.md).

## Planned

- **agterm-server for Windows.** A native Windows server, so upstream agterm on a Mac and agterm-linux attach to a Windows machine's sessions over ssh, as they attach to a Linux host today. It starts once the Windows client reaches parity with the WSL server.
- **zmx-win upstream.** Offer the Windows support to upstream zmx, so persistent Windows sessions are not tied to this fork.

## Reaching users

- **Clear entry points.** Give the GitHub repository a description and topics that state the positioning above, and give zmx-win a README of its own for people who need persistent Windows sessions without agterm.
- **Upstream listing.** Ask upstream agterm, in its Discussions, to list agterm-win in its README's Related projects beside agterm-linux and agwinterm.
- **Store first.** Lead announcements with the Microsoft Store badge, the install with no warnings.
- **Demo.** A short recording of agents in WSL sessions reporting status in the sidebar, driven by `agtermctl`; once the Windows server ships, a Mac driving agents on a Windows machine.
- **Communities.** Show the Windows agent workflow where Claude Code and Codex users meet, and announce zmx-win separately for terminal and tmux users.
- **Contributors.** Tag small, well-described issues `good first issue` so a first contribution has an obvious start.
- **Sponsorship.** Once the project has users and outside contributors, check it against open source programs such as GitHub Sponsors and Anthropic's Claude for Open Source.
