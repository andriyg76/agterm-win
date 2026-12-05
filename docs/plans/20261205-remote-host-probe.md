# Remote host probe: shell, platform, running terminal, server

Issue: #198 (Install and release, Transport). Before anything is downloaded or changed on a host, agterm asks it
what it is and decides: attach, start, install, or say there is nothing for this platform.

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
| Windows AMD64 / ARM64 | none yet; `windows-<arch>` zip once released |
| PowerShell on Linux, other OS | refused with the reason |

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
Open: how the probe tells agterm-linux is installed (its binary on PATH, read from agterm-linux), and what a server
and a terminal started later on the same host do to each other's daemons.

## 5. Control API

`agtermctl server probe HOST [--json]`: shell, OS, architecture, running terminal (`version` kind and version), asset
or the reason there is none, installed server version, and the action. CLI-only like `server install` (the
exemption list in `.claude/rules/control-api.md`). `server install` and the app's remote window open run the same
probe first.

## Tests

Host-free: each probe output row, each platform row, each `version` row, the shim's `.probe` plan.
Manual on `winx64`: DefaultShell cmd, PowerShell and `agterm-ssh.exe`; agterm-win running and stopped (the start ask);
WSL with bash and fish.
