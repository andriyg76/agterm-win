# Deliberate divergences from upstream agterm

agterm-win follows [upstream agterm](https://github.com/umputun/agterm) in features and direction (see `AGENTS.md`).
The features below are kept on purpose although upstream does not have them, or has them in another form. They are
product decisions of agterm-win (owner, 2026-12-13): keep them, do not list them as cleanup in core reviews, and do not
flag them as unexplained differences in parity checks. A change to one of them still compares with upstream where
upstream has a related feature.

| Feature | agterm-win | Upstream | Where |
|---|---|---|---|
| Remotes file format | `remotes.conf` holds typed TOML records: one `[remote.NAME]` table per host (`wsl`, `ssh`, `putty`, `docker`, `cmd`), `[defaults.TYPE]` overrides, a docker container's create table; an old `remote.properties` is migrated | one `destination [label]` line per host | `RemotesConf.swift`, `RemotesConf+Container.swift`, `RemotesMigration.swift` (#570) |
| App icon color | `agtermctl app icon <color>` and Settings pick the app icon's color | one icon | `HostAdapters/AppIconColor.swift`, `AppCommands.swift`, `app.icon` (#454) |
| ssh:// links | agterm registers for the `ssh` scheme (Settings ▸ System, installer task, MSIX protocol) and a Ctrl+clicked `ssh://` link opens a session running ssh in Windows, WSL or Docker, offering the OpenSSH Client install and the SSH agent | ⌘-click opens web links only; no `ssh` handler | `SshLink.swift`, `SshLinkHandler.swift`, `NativeShell+SshLinks.swift`, `SettingsWindow+System.swift` (#909) |
| Default terminal | agterm registers as Windows' default terminal application (Settings ▸ System, installer task): a console program started outside a terminal is handed to agterm through OpenConsole.exe and `ITerminalHandoff3` and opens as a session; ships Windows Terminal's OpenConsole.exe and OpenConsoleProxy.dll | no equivalent on macOS | `NativeDefTerm.cpp`, `DefaultTerminal.swift`, `PseudoConsole(handoff:)`, `scripts/fetch-openconsole.ps1` (#908) |
| Dialog style | app dialogs as terminal-style asks or classic cards: `agtermctl dialog style classic\|terminal\|toggle` | one style | `HostAdapters/DialogStyle.swift`, `DialogCommands.swift`, `dialog.style` (#311) |
| Always dark terminal | Settings ▸ Appearance and `agtermctl theme set --always-dark on\|off` keep the terminal, title bar and frame dark under a light theme; a Windows UI setting only, absent from the catalog and presentation protocols | no such setting | `TerminalTheme.swift`, `alwaysDark` on `theme.set`/`theme.list` |
| Window name tint | a window's name in the title bar takes a color: `agtermctl window tint`, `window new --tint`, saved with the window in `windows.json`, a server window's too: agterm-server neither keeps nor serves it (#847) | no window tint | `WindowLibrary+Index.swift` (`WindowEntry.tint`), `SidebarTint.windowPlacement`, `window.tint` |
| Default directory | new sessions start in a per-workspace or per-window folder: `agtermctl workspace default-dir`, saved as the workspace's `defaultDir` | no per-workspace folder | `HostAdapters/WorkspaceDefaultDirectory.swift`, `Workspace.defaultDirectory`, `workspace.default-dir` (#477) |
| Launch profiles | a Windows host lists the shells it starts (cmd, PowerShell, WSL, ...) in `version` and starts one by name: `session new --profile`, saved as the session's `profile`; a Windows server reads its own `profiles.properties`; a Linux server lists the bash, zsh and fish of its `/etc/shells` with the account's shell as the default, adds its own `profiles.properties` lines (created only by Edit Profiles…, which opens it in `$VISUAL`, `$EDITOR`, nano, vim or vi), and runs a listed shell with shell integration; and `version` carries the command line (`profilesEditor`) that edits it there, which Session ▸ New Session ▸ Edit Profiles… runs as a new session; the default profile for each remote is kept on this PC | the account's login shell only | `AgtermLaunchProfiles/`, `ServerProfiles.swift`, `ServerActions+Profiles.swift` (#382) |
| Server ensure on attach | opening a remote window (WSL, docker, ssh) checks the host's agterm-server first and offers to install, start or replace it, asking the user before any install; `agtermctl server updates ask\|replace\|older` decides a server of another version | the window attaches to any server speaking a compatible protocol and retries while none answers; installing is a manual `agtermctl server install` | `RemoteHostState.swift`, `ServerVersionDifference.swift`, `WSLServerEnsure.swift`, `server.updates` (#333, #622) |
| Menu bar | Session, Edit, View, Navigate, Window, Help: Session holds workspace and session actions with New Session on the window's own host, New Session Elsewhere and Remote ›, then Open Recent and Quit; Edit ends with Preferences › (Settings and the config files); Window holds window, remote-window and phone items with Close Window; a gear button in the title bar opens Settings, with its own Settings ▸ Interface toggle (`InterfaceElement.settingsButton`, which a Mac's Settings does not list); a bar too narrow for every tab gathers the rest under a closing … tab, keeping 120 px for the title (owner, 2026-12-17) | macOS's File, Edit, View, Window menus and the app menu's Settings | `NativeMenu.swift`, `MenuBarLayout.swift`, `TitleBar.swift` |
| ssh questions in a server window | while a server window is open, its remote commands, warm shells and panes run ssh with `SSH_ASKPASS` (agterm-askpass.exe, carried into WSL by `WSLENV`) and agtermCore's own ssh with `BatchMode=no`: a key passphrase, a password, a server's own prompt and an unknown host key are asked in that window (masked, sealed in memory; a passphrase and a password are kept for the window until it closes, never saved; Don't Connect is a host key's default); Cancel holds the window's logins until Retry (lead and owner, 2026-12-28) | `BatchMode=yes` always; a key must be in the agent | `Askpass.swift`, `AskpassService.swift`, `NativeAskpass.cpp`, `NativeSecret.cpp`, `agterm-sh/cmd/agterm-askpass` (#588) |
| Grok Build and Cursor hooks | the agent skill and status hooks are installed for Grok Build and Cursor as well | Claude Code, Codex and the agents upstream lists | `AgentHooksSetup+Grok.swift`, `AgentHooksSetup+Cursor.swift` (#395) |

The snapshot fields these add (a workspace's `defaultDir`, a session's `profile`) are optional and decoded
with `decodeIfPresent`, so a snapshot without them still loads.

Adding a feature to this list is the owner's decision; record the date and the reason in the row's PR.

## Upstream proposals

These live in the fork for now and are meant to go upstream as proposals (a PR in `agushuley/agterm`, never a post to
`umputun/agterm`). Keep them close to upstream's code so the PR moves them as they are; issues labeled
`upstream-backport` track the rest.

| Feature | agterm-win | Where |
|---|---|---|
| User manager bus | agterm-server waits for the systemd user manager and heals a bus that WSLg's mount over the runtime directory hides (`heal-user-manager`) | `AgtermServerKit/UserManagerBus.swift` (#186), WSL simulation in Docker #435 |
| Server without systemd | where systemd is not pid 1 (a container), the installer starts agterm-server as a detached `setsid` process logging to its state directory; `--start` starts an installed server | `scripts/server-host-install.sh`, `ServerInstall.posixStartLine` |
| Server self-update | `agterm-server update [--check]` on a Windows or Linux host downloads the latest agterm-win release's server archive with curl (wget), checks its sha256 and installs it, keeping live sessions; refuses a development build, a copy outside `.local/lib/agterm-server` and a packaged one (`channel`) | `agterm-server/Update.swift`, `agtermCore/ServerUpdate.swift`, `ReleaseFeed.swift` (#609) |
