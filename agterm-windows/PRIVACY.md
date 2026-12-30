# agterm-win privacy policy

Effective 2026-12-30. Applies to agterm-win, the Windows build of agterm, however it is installed:
the Microsoft Store, winget, Chocolatey or the installer from this repository's releases.

## Summary

agterm-win collects nothing about you and sends nothing to its developer.
It has no account, no telemetry, no analytics, no crash reporting and no advertising.
Everything it stores stays on your computer, in files you can read, move or delete.
The one exception: once you pair an iPhone, alerts for that phone pass through a push relay (below).

## Network access

agterm-win connects to the network only for something you set up or ask for:

- **Installing agterm-server** downloads the agterm-server release matching this build from GitHub
  (`github.com/andriyg76/agterm-win`), for the WSL distribution or ssh host you install it on, and checks it against
  a SHA-256 sealed into this build.
  GitHub sees an ordinary download request, under [GitHub's privacy statement](https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement).
- **Remote hosts** you name in `remotes.conf` or in Settings (ssh hosts, Docker containers, another computer's
  agterm) are reached with your own `ssh`, `docker` or `wsl`, under your keys and settings. A password or passphrase
  ssh asks for and you answer in agterm-win is kept in memory, encrypted, for that window until it closes, and never
  saved.
- **Updates**: the Store app asks the Microsoft Store whether an update is waiting. Other installs read the latest
  release from GitHub (`api.github.com/repos/andriyg76/agterm-win/releases/latest`) when you choose Help ▸ Check for
  Updates, or on a schedule if you agreed to automatic checks when asked; an installer it downloads is checked
  against the release's SHA-256 before it runs.
- **iPhone alerts**: with an iPhone paired in Settings ▸ Phones, when an agent waits on you agterm-win sends the
  phone an alert through agterm's stateless push relay, `push.agterm.com`, which hands it to Apple Push Notification
  service. The alert carries this computer's name, the session's name and identifiers, the agent's question when
  there is one, and the registration the phone gave at pairing. agterm-win sends no alert for a phone you remove. The phone itself reaches this computer over your ssh server with its own
  key; agterm-win opens no listening port.
- **Links and pages**: links you open from the terminal go to your default browser. A page you or a program open
  inside agterm-win from a URL, such as a local dev server, is loaded by Microsoft Edge WebView2.

Programs you run inside agterm-win (shells, ssh, git, coding agents) use the network as they normally do.
agterm-win does not see, log or forward their traffic.

## What is stored on your computer

State is under `%USERPROFILE%\.local\state\agterm-win` and config under `%USERPROFILE%\.config\agterm`, the same for
the Store app and every other install, beside one registry key. `AGTERM_STATE_DIR` names another state folder,
which then holds the config in its `config` folder. agterm-win 0.44.1.11 and earlier kept both in
`%LOCALAPPDATA%\agterm-win`; the first start of a later version moves them while the new folders hold none, and ends
the Live sessions an older version started, removing their `zmx` folder.

| File | What it holds |
|---|---|
| `native.json` | Settings: theme, font and size, notification choices, window position and size, the default launch profile, whether each WSL distribution's agterm-server starts at launch, and the local sessions open at quit. Each session keeps its name, the command line it started with and the folder it was last in, so it can start there again. |
| `keymap.conf`, `profiles.properties`, `remotes.conf`, `themes\` (config) | Your key bindings, launch profiles, WSL and remote hosts, and themes. agterm-win writes the keymap only when you choose Edit Keymap. |
| `windows\wsl-<distribution>.json` | How agterm-win last showed an agterm-server's sessions, so the sidebar fills at once on the next start. |
| `phone-push.json` | For each paired iPhone, the push registration it gave. The phone's public key is a line agterm-win adds to your ssh server's `authorized_keys`. |
| `agterm-win.log` | A diagnostic log of warnings and errors. Started with the log level `debug` or `trace`, also start and stop, sessions opened and closed, the commands that started them, and the title and text of notifications posted to a session. It does not record what you type or what programs print. |
| `crash.log` | Written only when agterm-win crashes: the error and where it happened. |
| `HKCU\Software\Classes\AppUserModelId\andriyg76.agterm-win` (registry, installs outside the Store) | The name and icon Windows shows on agterm-win's notifications. |

Its sockets are in the state folder too, which Windows opens only to your account and administrators, and carry
nothing off the machine: `agterm-<id>.sock`, the control socket `agtermctl` talks to, and, with Settings ▸ General ▸
Restore sessions set to Live sessions, `z\<id>`, the sockets and logs of the `zmx` processes that keep each local
session's shell running between starts.

Terminal contents and scrollback stay in memory: they are not written to disk and are gone when a session
closes. With Live sessions, a `zmx` process per pane keeps its shell and screen in memory after agterm-win closes,
until you close the session, start agterm-win with Fresh shells, or sign out.

So that Claude Code, Codex, GitHub Copilot CLI and Antigravity CLI can show their status in the sidebar, agterm-win
installs status hooks on its first start and after each update, as agterm on a Mac does. It copies its PowerShell
status scripts to `%USERPROFILE%\.config\agterm\agent-status`. It adds hook entries that run those scripts to
`%USERPROFILE%\.claude\settings.json`; when Codex is installed, to `config.toml` in Codex's folder (`CODEX_HOME`,
else `%USERPROFILE%\.codex`); when Copilot CLI is installed, to `hooks\agterm-status.json` in its folder
(`COPILOT_HOME`, else `%USERPROFILE%\.copilot`); and when Antigravity CLI is installed, to
`%USERPROFILE%\.gemini\config\hooks.json`. Each file it changes is first saved beside itself as `.bak`, and
everything else in it is kept. So that agents without hooks (gemini, aider, cursor-agent, crush, goose) show as working
while they run, it also adds a line between `agterm agent-status` markers that loads its shell integration to
`%USERPROFILE%\.bashrc` when that file exists or Git Bash is installed, to Windows PowerShell's
`Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1` when you have a profile there or its execution policy
runs one (RemoteSigned, Unrestricted or Bypass), and to
PowerShell 7's `Documents\PowerShell\Microsoft.PowerShell_profile.ps1` when PowerShell 7 is installed; a signed
profile is left alone. The scripts only report a status to agterm-win's own control socket.

Sessions served by agterm-server keep their state inside your WSL distribution, under the Linux account's
`~/.local/state/agterm`, where they keep running after agterm-win closes.

Local sessions started with `--local` are held by `zmx` processes on this computer until you close them or sign
out.

## Removing your data

Remove paired phones in Settings ▸ Phones first, which takes their lines out of `authorized_keys`. Then close
agterm-win and delete `%USERPROFILE%\.local\state\agterm-win`, your config files in `%USERPROFILE%\.config\agterm`,
any `%LOCALAPPDATA%\agterm-win` an older version left, and on an install outside the Store the
`HKCU\Software\Classes\AppUserModelId\andriyg76.agterm-win` registry key. Uninstalling, the Store app included, leaves
these folders in place, since they are outside the package, so delete them yourself if you want nothing left behind. agterm-server's data in WSL is removed
with `~/.local/state/agterm` there, or with the distribution. The status hooks are removed by deleting
`%USERPROFILE%\.config\agterm\agent-status`, agterm-win's entries in `%USERPROFILE%\.claude\settings.json`, and the
block between the `agterm-win agent-status` markers in Codex's `config.toml`, and the blocks between the
`agterm agent-status` markers in `.bashrc` and the PowerShell profiles.

## Children

agterm-win is a developer tool. It is not directed at children and collects no data from anyone.

## Changes

Changes to this policy are made in this file, so its history is the record of every version.

## Contact

Questions about this policy: open an issue at https://github.com/andriyg76/agterm-win/issues.
