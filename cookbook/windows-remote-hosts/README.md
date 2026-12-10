# Windows remote hosts

Let a coding agent edit agterm for Windows' `remotes.conf`: add, change or remove a server host reached over Windows OpenSSH, PuTTY's plink, WSL, docker, a container on an ssh host, or a command of your own.

Author: [@andriyg76](https://github.com/andriyg76)

## What it does

agterm for Windows reaches its server hosts through `remotes.conf` records and has no ssh client of its own. Its `SKILL.md` teaches a coding agent the file's format, to ask which client you use, to check the client is installed, to write the record without touching the ones you wrote, and to verify it with `agtermctl`.

A host defined this way works wherever a remote name does: File ▸ Attach Remote…, Open Remote Window…, New Remote Session…, `agtermctl zmx tree|attach`, `window remote open`, `server install`.

## Requirements

- agterm for Windows 0.46.0 or later, which reads `[remote.NAME]` records.
- The client for the transport: Windows OpenSSH (`ssh.exe`), PuTTY's `plink.exe`, WSL, or docker.
- For ssh and plink, key authentication to the host (an agent, a key file, Pageant or a saved PuTTY session): agterm's calls run without a console, so a password prompt cannot be answered.

## Setup

Install the skill by copying `SKILL.md` into your agent's skills directory, for example `%USERPROFILE%\.claude\skills\windows-remote-hosts\SKILL.md`. Or add a record to `%USERPROFILE%\.config\agterm\remotes.conf` by hand:

```toml
[remote.box]
ssh = 'agterm@box.lan'
```

## Usage

Ask the agent: "add my server box.lan to agterm over plink", or "add the container app on box to agterm". Then:

```powershell
agtermctl server install box
agtermctl window remote open box
```

More records:

```toml
[defaults.putty]
program = 'C:\Program Files\PuTTY\plink.exe'

[remote.winbox]
putty = 'winbox'

[remote.Ubuntu]
wsl = 'Ubuntu'

[remote.box-app]
docker = 'app'
on = 'box'
args = '-u agterm'

[remote.via-wsl]
cmd = 'wsl.exe -d Ubuntu -e ssh {tty} agterm@box.lan {cmd}'
```

For a host you need once, pass the command with the request instead of writing it:

```powershell
agtermctl window remote open box --line "ssh {tty} agterm@box.lan {cmd}"
```

## How it works

agterm runs a record's command with the remote command it needs at that moment: `/bin/sh -c SCRIPT` for a listing or a probe, `/usr/bin/env … zmx attach …` for a pane, `cmd /d /c LINE` for a Windows host. `wsl.exe -e` and `docker exec` take those as separate words. ssh and plink join their arguments with spaces into one line for the login shell, which would split the script apart, so their command ends with `{cmd}`, where agterm puts the whole command as one POSIX-quoted word. A docker record `on` an ssh record quotes its own words the same way.

A pane's attach runs in a ConPTY and needs a pty; every other call runs on pipes. ssh's `-t` asks for a pty only on a console, but plink's forces one even on pipes, so `{tty}` becomes `-t` on a pane's attach and nothing on the other calls.

## Limits

- No password or interactive host-key prompt: set up keys and accept the host key once from a terminal first, or pin it (plink `-hostkey` in `args`).
- `agtermctl`'s `-p`, `-i` and `-J` are refused for a defined name; those go into `~/.ssh/config`, the PuTTY session or `args`.
- A Linux account's login shell must be POSIX.
