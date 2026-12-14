# Remote host probe: shell, platform, running terminal, server

Issue: #198 (Install and release, Transport). Before anything is downloaded or changed on a host, agterm asks it
what it is and decides: attach, start, install, or say there is nothing for this platform.

Superseded for Windows hosts by #608: the shell detection, the cmd/PowerShell lines and every install or start on a
Windows host are gone; such a host answers through its `agterm-ssh.exe` and the probe is POSIX only.

## Stages (owner, 2026-12-05)

1. **Probe** — done (8bb93de): `RemoteHostProbe` (sections 1, 2), `server install` runs it first, `server probe`.
2. **Server distribution** — done for Linux and Windows (PR #384; Windows upgrade verified on winx64 2026-12-06):
   get the server onto the host in the probed shell's syntax:
   - Linux and Linux containers: the tarball, unpacked as today, through the found form (`/bin/sh -c` or the remote's
     own command); the installed version read back.
   - `agterm-server-win.exe` builds on winx64 (2026-12-05, `swift build --product agterm-server-win`): POSIX code is
     guarded, not yet ported. On Windows the process table cannot be read (terminate by pid only), `ServerProcess` runs
     helpers through `Process`, daemons start with no systemd scope, a console control event stops the server, and
     `ServerConfiguration` still demands `XDG_RUNTIME_DIR` and a `/`-rooted path, so `serve` refuses to start there.
     Next: a Windows runtime/state layout, zmx-win as the daemon, Toolhelp32 process table, then `AgtermServerTests`.
   - Windows (owner, 2026-12-06): `agterm-windows/scripts/package-server.ps1` packs `agterm-server-<v>-windows-<arch>.zip`
     (`agterm-server-win.exe`, `agtermctl.exe`, `zmx.exe`, the agent hooks, the skill), and the release vouches for it in
     `agterm-server.sha256` beside the tarballs. The layout is Linux's: unpacked by Windows' own `tar.exe` from stdin into
     `%USERPROFILE%\.local\lib\agterm-server`, the server's `agtermctl.exe` and `agterm-server-win.exe` in
     `%USERPROFILE%\.local\bin`. A running exe can be renamed but not deleted, so the upgrade renames it to `.old` and
     the next start removes it. The executables link the Swift runtime and vcruntime statically
     (`--static-swift-stdlib`, `libvcruntime.lib`); only `msvcp140.dll` ships beside them in both directories, because
     the static Swift libraries are built `/MD` and lld refuses `libcpmt.lib`, with the `vcruntime140.dll` and
     `vcruntime140_1.dll` it imports, which Server Core lacks (agterm-71, ltsc2025 container). Nano Server runs no Swift
     exe: Foundation and swiftCore import user32 and advapi32 entry points Nano does not have. Lines go through cmd alone, with
     `--argv-stdin` for unsafe words (section "Windows hosts without the shim").
   - One install for every client (owner, 2026-12-06): `agtermctl server install` on a Mac, Linux or agterm-win picks
     the asset from the probe (`RemoteHostProbe.Server`, `ServerInstall.Target`) and runs two lines in the probed shell
     (section "Windows deployment").
   - Agent hooks on Windows: the server installs agterm-win's PowerShell adapters (`AgentHooksSetup`, now in `agtermCore`)
     with its own agtermctl into the same `~/.config/agterm/agent-status`; whichever installed last serves both.
3. **Server start** — done in `agterm-server-win install` and `install.sh` (PR #384); a container without systemd gets a
   detached server from `install.sh` (with a private `XDG_RUNTIME_DIR` when none is set), and `install.sh --start` /
   `agterm-server-win start` start an installed one. Linux with systemd as today; without systemd a detached process (section "Defined remotes");
   Windows outside the ssh session's job: a scheduled task at logon in the user's session, run at once, as systemd's
   `enable` and `start` (owner, 2026-12-06); a container without Task Scheduler gets a detached process. Each waits,
   bounded, for the socket.
4. **Shells on a Windows host** — agterm-win and the server list their shells and the client starts the default or the chosen one
   (section "Shells on a Windows host").
5. **Terminal or server, CLI and agterm-win's remote.properties hosts** — done in PR #384: `RemoteHostState` (section 3's
   table, #333's version rules, section 4's asks), `server probe` reports it, `server start [--start-server |
   --wait-terminal S] [--start]`, and agterm-win's WSL ensure asks Start agterm-server or Wait for agterm-linux.
6. **Ensure on attach** — install, start and upgrade a Windows host's server when a window attaches (section "Attach to a
   Windows host", #394). agterm-win's server window to a Windows `remote.properties` name: `RemoteHost.inspect` registers
   the cmd transport (`RemoteWindowsHosts`, `RemoteWindowsLine`: base64 words instead of section "Windows hosts without
   the shim"'s `--argv-stdin`, so no builder changes its signature and the streams keep stdin), reads the server's facts,
   and starts through `agterm-server-win start`. A Mac's ensure and its use of the cmd transport follow.
7. **Handover** — `version` decides attach, start or install (section 3); the asks: start agterm-win, and
   on Linux start the server or wait for the terminal (section 4); the handover from server to terminal after that.

## Windows deployment

Two cmd lines, the same for ssh (cmd as the login shell), PowerShell (`cmd /d /c '…'`) and a defined remote
(`cmd /d /c …` as its words). Neither line holds a quote: Process and Go quote an argument with `\"`, which cmd does
not read, and `cd /d %USERPROFILE%` takes a profile path with spaces unquoted.

1. Unpack: `cd /d %USERPROFILE% && (if exist .local\lib\agterm-server.new rmdir /s /q …) && mkdir … && tar -xf - -C …`,
   the zip on stdin.
2. Install: `cd /d %USERPROFILE% && .local\lib\agterm-server.new\agterm-server-win.exe install`. The new server is
   `install.sh`'s counterpart: stops the running server (the task, then its own image's processes; zmx daemons keep
   their sessions), moves each file into `.local\lib\agterm-server` and `agtermctl.exe` with the C++ runtime DLLs into
   `.local\bin` (a busy file is renamed `.old-<time>` first, and the next install removes leftovers), registers the
   logon task `agterm-server` running `serve --state-dir %USERPROFILE%\.local\state\agterm-server` and runs it, starts
   a detached process when no task comes up (a container, or no interactive logon), waits for `version` on the
   server's socket, and installs the hooks. Exits as `install.sh`: 0, 3 hooks incomplete, 1 failed.

The Windows server resolves its state as upstream's does: `--state-dir`, `AGTERM_STATE_DIR`, then its default
(owner, 2026-12-06). The logon task names `--state-dir`, so a user-level `AGTERM_STATE_DIR` left on the host does not move
it. A server started from a task owns its console alone and frees it, so no window stays; with no console, or a detached
start's missing handles, it logs to `agterm-server.log` in its state directory. An ONLOGON task takes an administrator,
so for any other user the install writes the same line to `HKCU\...\Run` and starts the server detached (winx64,
non-admin `agterm-e2e`, 2026-12-06).

## 1. Shell family

One line that no target shell rejects:

```
echo agterm-probe '%OS%'
```

| Shell | Output |
|---|---|
| sh-compatible (bash, zsh, dash, ksh; fish and tcsh land here too, and run our `/bin/sh -c '…'` wrapper) | `agterm-probe %OS%` |
| cmd | `agterm-probe 'Windows_NT'` |
| PowerShell 5.1 / 7 | `agterm-probe` and `%OS%` on separate lines |
| `agterm-ssh.exe` as DefaultShell | `agterm-probe agterm-ssh <version>` (the shim recognizes the probe) |

Anything else: unknown shell, refused with the host's output. The parser finds the line starting `agterm-probe`, so a
login banner or cmd's `\r` does not matter.

## 2. Platform

A second call in the found family: sh `uname -sm`; cmd `echo %PROCESSOR_ARCHITECTURE%`; PowerShell `$IsWindows` and
`$env:PROCESSOR_ARCHITECTURE`; the shim `GetNativeSystemInfo`. PowerShell install lines run as `cmd /c "…"`, so
DefaultShell need not change.

| Platform | agterm-server |
|---|---|
| Linux x86_64 / aarch64 | `linux-<arch>` tarball |
| Darwin | none: a Mac is an origin in Live sessions mode |
| Windows AMD64 / ARM64 | none yet; `windows-<arch>` zip with `agterm-server-win.exe` once released |
| PowerShell on Linux, other OS | refused with the reason |

The Windows server executable is `agterm-server-win.exe` (owner, 2026-12-05). Every place that names the server binary
(the installed-version check, the start, `ServerInstall`'s paths) takes it from the platform, never a fixed
`agterm-server`.

## 3. Running terminal or server

`agtermctl version --json` on the host, in its shell family (through the shim on Windows):

| `version` | Host | Action |
|---|---|---|
| `macCatalog` | origin terminal: Mac in Live sessions, agterm-linux, agterm-win (#356) | attach |
| `versions` + `headless` | agterm-server | attach; another version asks (#333) |
| neither | a terminal that cannot serve (Mac outside Live, old build) | say what to enable or update |
| no answer / no `agtermctl` | nothing running | start what is installed, else install |

## 4. Start asks first

agterm-win installed but not running (the shim is present, the socket does not answer): agterm asks
"agterm-win is installed on HOST but not running. Start it?" and starts it only on Start, through a one-off scheduled
task in the logged-on user's session (`schtasks /RU <user> /IT`, then `/Run`; a child of the ssh session would die with
it). No logged-on user: refused with that reason. After the start, wait a bounded time for the socket.
The CLI asks nothing: `--start` starts, without it the command exits non-zero naming `--start`.

Linux with agterm-linux installed but not running: agterm says so and asks "Start agterm-server, or wait for the
terminal?". Start runs the server as today (systemd); Wait polls `version` until the terminal answers with
`macCatalog`, bounded and cancellable, then attaches. CLI: `--start-server` or `--wait-terminal [SECONDS]`, neither
exits non-zero naming both. No terminal installed: the server starts without asking, as today.
agterm-linux counts as installed when `agterm-linux` resolves on the host's PATH (owner, 2026-12-05), asked with
`command -v agterm-linux`, since `which` is missing from minimal images.

### Server and terminal on one host (read from agterm-linux b1445afb)

- agterm-linux installs `/usr/bin/agterm-linux` and its own `/usr/bin/agtermctl`, which defaults `AGTERM_STATE_DIR` to
  `~/.local/share/agterm` (`agterm-linux/Sources/agtermctl/main.swift`); the app uses the same directory
  (`PersistenceStore.defaultDirectory`). agterm-server uses `~/.local/state/agterm`.
- So today they never collide: two locks, two sockets, two zmx directories (`/tmp/agterm-zmx-<hash>` for the app,
  `$XDG_RUNTIME_DIR/agterm-zmx-<hash>` for the server), and two separate sets of sessions.
- A remote command's `PATH="$PATH:…:$HOME/.local/bin"` puts `/usr/bin` first, so where agterm-linux is installed a
  bare remote `agtermctl` reaches the terminal, never the server.
- State format: the server keeps one `workspaces.json`; the app keeps `windows.json` and `windows/<id>.json`, and
  migrates a legacy `workspaces.json` into one window only while `windows.json` is absent (`WindowLibrary`).

Handover, proposed (owner interest, 2026-12-05): the terminal stops the server cleanly and serves its sessions, and a
viewer notices through its reconnect, whose `version` now carries `macCatalog` (`checkVersions` re-reads it on every
reconnect). Needs: one state directory and one zmx directory for both, or the terminal adopting the server's;
the server reading back what the app wrote (it reads only `workspaces.json`); claims, so a Live launch does not reap
the server's daemons; a clean stop that systemd's `Restart=` does not undo; a viewer's server-opened window
reconnecting to an origin terminal without `--origin-window`. Until then, the terminal and the server stay apart and
the probe prefers the terminal.

## Shells on a Windows host (owner, 2026-12-05)

A Mac or Linux host has one login shell; a Windows host has several, so every Windows host a client attaches to, the
terminal and the server alike, serves its launch profiles and the client starts the default or the chosen one.
Divergence from upstream for the same reason `LaunchProfile` exists locally. One contract, two hosts:

| | agterm-win (origin, #331) | agterm-server-win |
|---|---|---|
| list | `NativeApp.profiles`: detected + `profiles.properties` | the same detection; no file, the server has no config directory |
| default | Settings' default profile | the profile that starts the server's own shell (`COMSPEC`) |
| `version --json` | `profiles` beside `macCatalog` | `profiles` beside `versions`/`headless` |
| start | the profile's command line, as the menu does | the default as the integrated shell; another as the pane's creation command |

- `LaunchProfile` and its detection move from `AgtermWinKit` to the `AgtermLaunchProfiles` library in `agtermCore`'s
  package, which agterm-linux never imports, so both hosts build the list with one code path.
- `version --json` carries `profiles: [{name, default}]`; command lines stay on the host. A Mac or Linux host sends
  none.
- `session.new` takes an optional `profile` name, matched ignoring case by `ControlDispatcher` against the host's
  `ControlActions.launchProfiles()`; no name means the default; an unknown name is refused with the list; a host
  without profiles refuses any name. The session records its profile (tree node `profile`, persisted).
  `session.split --profile` follows once the split's shell is chosen per pane.
- Client (agterm-win remote window, on either host): New Session and its menu list the host's profiles exactly as the
  local window lists local ones, the default first and on the usual key, the others in the submenu. With no
  `profiles` the client shows the plain New Session as today. An upstream Mac or agterm-linux viewer ignores the field
  and always gets the default.
- CLI: `agtermctl session new --profile NAME`; `agtermctl version` lists the profiles.
- Order: the core move and the protocol first (one PR, both hosts answer `profiles` and `profile`), then the client
  menu. The #331 origin work and this PR touch `NativeApp`'s `version` hook; agree the field on the bus first.
- Tests: list building and override in core, the `version` field from both hosts, name resolution and refusal,
  restore with the recorded profile; manual on `winx64`: a remote window on agterm-win and on agterm-server-win
  starting cmd, PowerShell and a WSL profile.

## Defined remotes: WSL, Linux and Windows containers

A `remote.properties` remote (`wsl.exe -d X -e`, `docker exec -i box`) runs its words as a program, with no shell
in between, so the line probe of step 1 has nothing to parse it. The probe tries programs in order and takes the first
that runs: `/bin/sh -c 'echo agterm-probe %OS%'`, then `cmd /c echo agterm-probe '%OS%'`, then
`powershell -NoProfile -c …`. A start failure (exit 126/127, docker's "executable file not found") moves to the next;
a container with none of them (distroless) is refused as having no shell. Every later command for that remote uses the
found form instead of the fixed `/bin/sh -c`, so a Windows container gets `cmd /c` lines.

| Remote | Probe answers | Notes |
|---|---|---|
| WSL, Linux container (glibc or musl, busybox sh included) | sh, Linux | server as on an ssh host |
| Windows container, nanoserver | cmd, Windows | no PowerShell, no Task Scheduler |
| Windows container, servercore | cmd, Windows | PowerShell present, cmd still wins the order |

A container has no desktop session, so step 4 never offers to start agterm-win there, and the Linux
"wait for the terminal" ask applies only where agterm-linux is installed.
Server start without systemd (owner, 2026-12-05): a separate detached process, no systemd required. Where no systemd
user manager answers (`systemctl --user` fails, as in a container whose pid 1 is not systemd), the start runs the server
in a session of its own (`setsid`, busybox included) with output to a log in its state directory, and returns once the
socket answers, bounded. The server's own state-directory lock keeps a second start from running a second server.
Nothing restarts it: a container restart ends it and its zmx daemons, and the next connect starts it again through the
same probe. Today the server is a systemd user unit only (`docker-remote/Dockerfile` boots systemd as pid 1 for that);
that case stays, and a case without systemd is added. On a Windows container, whether a process started by
`docker exec` outlives it is unverified.

## Windows hosts without the shim (owner, 2026-12-05)

agterm-win and agterm-linux reach a Windows host through plain cmd, with no `agterm-ssh.exe` and no PowerShell: the
probe says the host is Windows, and the client builds cmd lines itself (as #260's `os=windows` did, now detected):
- `agtermctl.exe` by absolute path: the server's install directory, else what `where agtermctl` found in the probe;
- the portable daemon name mapped to the local one in the client (`ZmxSupport.localDaemonName`), and the cmd guard for
  a gone session built there;
- cmd cannot carry `%` or `"` safely in a `/c` line, so a word holding one, or a control character, never goes into
  the line: the client sends `agtermctl.exe --argv-stdin` and the words as a JSON array on stdin (new CLI flag, CLI-only).
  A pane attach keeps stdin for the terminal; its words are hex names and fixed assignments, refused if unsafe.
- A host whose DefaultShell is PowerShell gets each line as `cmd /d /c "…"` if that holds up on `winx64`, else it is
  refused with a hint to keep sshd's default cmd.
`agterm-ssh.exe` as DefaultShell stays only until this path works in agterm-win and its cases pass, then it is removed
(owner, 2026-12-06): an unchanged upstream Mac, which sends only `/bin/sh -c '…'`, then no longer reaches a Windows host.

## Attach to a Windows host: ensure first (owner, 2026-12-06)

Install, start and upgrade are part of the attach, not separate steps. Opening a remote window
(`window.remote.open`, the app's remote picker) to a Windows host runs the same ensure as a WSL distribution today:
`RemoteHost.inspect` → `WSLServerEnsure.plan` → `carryOut` (`agterm-windows/Sources/agterm-win/NativeShell.swift`), with
the Windows target from the probe:
- inspect: `ServerProbe.target`, then `ServerInstall.versionCommand` (cmd line, the server's `AGTERM_STATE_DIR`);
  no `agtermctl.exe` in `.local\bin` → `missingInstall`; installed but no answer → `serviceStopped`.
- start: `agterm-server-win install`'s start alone (the logon task's `/Run`, else the `Run` value line, detached), then a
  bounded wait for `version`; no systemd user manager steps (`awaitUserManager`, `heal-user-manager`) on Windows.
- install and upgrade: `agtermctl server install` as today, which reads the version in the probed shell; a differing
  version asks through `ServerVersionQuestion` per `ServerUpdatePolicy` (#333), Update replaces the running server
  (`.old-<stamp>`), Keep connects to the installed one.
- then attach over the cmd transport (section "Windows hosts without the shim").
The Mac and agterm-linux get the same ensure through core once the transport is in core; the upgrade between two
intermediate releases is tested through this attach (#394).

## 5. Control API

`agtermctl server probe HOST [--json]`: shell, OS, architecture, running terminal (`version` kind and version), asset
or the reason there is none, installed server version, and the action. CLI-only like `server install` (the
exemption list in `.claude/rules/control-api.md`). `server install` and the app's remote window open run the same
probe first.

## Tests

Host-free: each probe output row, each platform row, each `version` row, the shim's `.probe` plan.
Manual on `winx64`: DefaultShell cmd and PowerShell; agterm-win running and stopped (the start ask); WSL with bash and fish.
Integration (`agterm-windows/tests/integration`): a Windows container (`servercore`, `nanoserver`) as a
`remote.properties` remote through `docker exec`, on CI's Windows runner and `winx64`, and ssh to the box's own
OpenSSH Server with DefaultShell cmd, each through probe, install, start, `version` with profiles, a session, and an
install of another version over the running server.
