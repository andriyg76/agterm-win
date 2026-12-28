# agterm-win

[![Windows build](https://github.com/andriyg76/agterm-win/actions/workflows/windows.yml/badge.svg?branch=windows-port)](https://github.com/andriyg76/agterm-win/actions/workflows/windows.yml)
[![Coverage Status](https://coveralls.io/repos/github/andriyg76/agterm-win/badge.svg?branch=windows-port)](https://coveralls.io/github/andriyg76/agterm-win?branch=windows-port)
[![Latest release](https://img.shields.io/github/v/release/andriyg76/agterm-win?display_name=release&label=release)](https://github.com/andriyg76/agterm-win/releases/latest)
[![GitHub downloads](https://img.shields.io/github/downloads/andriyg76/agterm-win/total)](https://github.com/andriyg76/agterm-win/releases)
[![Chocolatey version](https://img.shields.io/chocolatey/v/agterm-win)](https://community.chocolatey.org/packages/agterm-win)
[![Chocolatey downloads](https://img.shields.io/chocolatey/dt/agterm-win)](https://community.chocolatey.org/packages/agterm-win)
[![Scoop version](https://img.shields.io/scoop/v/agterm-win?bucket=https://github.com/andriyg76/scoop-bucket)](https://github.com/andriyg76/scoop-bucket)
![Windows 10 or 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D6)
![x64 and ARM64](https://img.shields.io/badge/arch-x64%20%7C%20ARM64-0078D6)
[![MIT license](https://img.shields.io/github/license/andriyg76/agterm-win)](https://github.com/andriyg76/agterm-win/blob/windows-port/LICENSE)
[![Last commit](https://img.shields.io/github/last-commit/andriyg76/agterm-win/windows-port)](https://github.com/andriyg76/agterm-win/commits/windows-port)
[![Commit activity](https://img.shields.io/github/commit-activity/m/andriyg76/agterm-win/windows-port)](https://github.com/andriyg76/agterm-win/commits/windows-port)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/andriyg76/agterm-win/badge)](https://scorecard.dev/viewer/?uri=github.com/andriyg76/agterm-win)

- **Reviews.** An agent asks you to read a plan, a diff or an HTML page. You write notes on its lines, answer the questions it pinned there, and it gets everything back when you press Submit.
agterm-win is a native Windows terminal with a workspace and session sidebar and a scripting API. Run PowerShell, Command Prompt, and WSL side by side, and control sessions from scripts or coding agents with the bundled `agtermctl`. The Windows port of [agterm](https://github.com/umputun/agterm) shares the `agtermCore` session model with the upstream macOS app.

- **Wire-compatible with agterm.** The same control protocol and `agtermctl` as upstream, from the shared `agtermCore`, so scripts and agent integrations target one API on every platform.
- **WSL as the default remote.** Start agterm-server in a WSL distribution from the sidebar; its sessions keep running when the app closes. The server is upstream's release build, unchanged.
- **Persistent local sessions** on [zmx-win](https://github.com/andriyg76/zmx-win), a Windows port of the session daemon upstream agterm uses.

Website: [agterm-win.gushuley.com](https://agterm-win.gushuley.com).

Next and planned work, including a native agterm-server for Windows that a Mac can attach to over ssh: [roadmap](docs/windows-roadmap.md).

## Install

<a href="https://get.microsoft.com/installer/download/9n0dd68bcxzx?referrer=appbadge" target="_self">
  <img src="https://get.microsoft.com/images/en-us%20dark.svg" width="200" alt="Get agterm-win from Microsoft Store" />
</a>
<a href="https://community.chocolatey.org/packages/agterm-win">
  <img src="https://img.shields.io/badge/Chocolatey-install-80B5E3?style=for-the-badge&logo=chocolatey&logoColor=white" height="40" alt="Install agterm-win from Chocolatey" />
</a>
<a href="https://github.com/andriyg76/scoop-bucket">
  <img src="https://img.shields.io/badge/Scoop-install-4A90D9?style=for-the-badge" height="40" alt="Install agterm-win with Scoop" />
</a>

The Microsoft Store package supports **Windows 10 version 1903 or later** and is available for **x64 and ARM64**. Open **agterm-win** from the Start menu. The Store package makes `agtermctl` available as an app execution alias.

[GitHub Releases](https://github.com/andriyg76/agterm-win/releases/latest) also provides an installer and a portable ZIP for each architecture, for **Windows 10 version 1809 or later**. The installer sets up a per-user install without admin rights and adds `agtermctl` to your `PATH`. For the portable build, extract the ZIP and run `agterm.exe`, then run `agtermctl.exe` from the extracted folder or add the folder to your `PATH`. Neither is code-signed yet, so SmartScreen warns on first run. agterm-win uses the [SignPath Foundation](https://signpath.org) for code signing: free code signing provided by [SignPath.io](https://about.signpath.io), certificate by SignPath Foundation ([code signing policy](https://github.com/andriyg76/agterm-win/blob/windows-port/agterm-windows/packaging/README.md#code-signing-policy)).

With [Chocolatey](https://community.chocolatey.org/packages/agterm-win), `choco install agterm-win` installs the same per-user installer for your architecture, and `choco upgrade agterm-win` updates it.

With [Scoop](https://scoop.sh), `scoop bucket add agterm https://github.com/andriyg76/scoop-bucket` and then `scoop install agterm/agterm-win` installs the portable build for your architecture with `agtermctl` on your `PATH`, and `scoop update agterm-win` updates it once agterm-win and its Live sessions are closed.

## Work with sessions

- **Launch profiles.** Start Windows PowerShell, PowerShell 7, Command Prompt, Git Bash, or an installed WSL distribution, or add your own with **File ▸ Settings ▸ Edit Launch Profiles…**. The sidebar names sessions from the program title or working directory, and you can give a session a fixed name.
- **Panes and navigation.** Split a session, open a scratch shell, and switch between sessions with the session palette. See the [Windows keyboard shortcuts](docs/windows-shortcuts.md) for defaults and keymap details.
- **Persistent WSL sessions.** Choose **File ▸ New Session ▸ Start agterm-server in** and pick a distribution. The app starts `agterm-server` inside that distribution, installing it when needed. Open a session on the server to keep its shell running when the Windows app closes. The [WSL guide](https://agterm-win.gushuley.com/wsl) covers local WSL sessions, the `AGTERM_*` variables in WSL bash, and working in server sessions.

## Script agterm-win

With agterm-win open, run these commands in PowerShell to create a session, list the sidebar tree and read the active session's terminal text.

```powershell
agtermctl session new
agtermctl tree --json
agtermctl session text
```

Use `agtermctl --help` to explore the CLI. The [upstream command reference](https://agterm.com/commands) and [cookbook](cookbook/) describe shared commands and workflows, including examples written for macOS.

## Documentation and support

- [Roadmap](docs/windows-roadmap.md): what is shipped, next and planned
- [Windows troubleshooting](docs/windows-troubleshooting.md): logs, state and config locations, common problems
- [Windows keyboard shortcuts](docs/windows-shortcuts.md)
- [Windows development and contributing](CONTRIBUTING.md#windows-development)
- [Windows packaging and releases](agterm-windows/packaging/README.md)
- [Privacy policy](agterm-windows/PRIVACY.md)
- [Report a Windows issue](https://github.com/andriyg76/agterm-win/issues)
- [Upstream agterm documentation](https://agterm.com/docs) for the macOS app and shared concepts

## Related projects

- [agterm](https://github.com/umputun/agterm) by [@umputun](https://github.com/umputun) is the upstream macOS app. agterm-win follows its features and behavior and merges its changes.
- [agterm-linux](https://github.com/melonamin/agterm-linux) by [@melonamin](https://github.com/melonamin) is the Linux port on the same `agtermCore`.
- [agwinterm](https://github.com/yeroo/agwinterm) by [@yeroo](https://github.com/yeroo) is an independent native Windows terminal inspired by agterm, and the reference for how the Windows UI looks and behaves.

## Attribution

agterm-win builds on upstream agterm: its `agtermCore` model, control API, `agtermctl`, and agent integrations come from there unchanged wherever Windows allows. Terminal emulation uses the VT engine of [Ghostty](https://github.com/ghostty-org/ghostty) (MIT), with native Windows rendering. Persistent sessions run on [zmx](https://github.com/andriyg76/zmx-win), a Windows fork of the session daemon upstream agterm bundles.

The bundled Nordic Light, Nordic Dark, Nordic Blue Light and Nordic Blue Dark terminal themes are adapted from [Nordic Theme](https://github.com/coltondick/nordic-theme-main) by [@coltondick](https://github.com/coltondick) (Apache-2.0, on the [Nord](https://www.nordtheme.com) palette); its license and notice ship in `licenses\nordic-theme`. The other bundled themes come from [iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes) (MIT).

Text pages color code with [SwiftHighlight](https://github.com/CreatureSurvive/SwiftHighlight) (MIT), as the Mac does; `agterm-windows\Packages\SwiftHighlight` holds the copy built here, and its license ships in `licenses\SwiftHighlight`.

## License

agterm-win is licensed under the [MIT License](LICENSE).
