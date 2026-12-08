# Windows remote hosts

Reach ssh hosts from agterm for Windows through the ssh client you choose (Windows OpenSSH, ssh inside a WSL distribution, or PuTTY's plink), each as a `remote.properties` line an agent can write for you.

Author: [@andriyg76](https://github.com/andriyg76)

## What it does

agterm for Windows reaches remotes through `remote.properties` lines, `NAME = COMMAND`, and has no ssh client or `remotes.conf` of its own. This recipe makes an ssh host one of those lines:

- `remote-line.exe` (from `remote-line.cs`) runs your ssh client with the remote command quoted into the one line ssh and plink hand to the login shell, and adds `-t` only for a pane's attach.
- `SKILL.md` teaches a coding agent to ask which client you use, build `remote-line.exe`, write the line, and check it with `agtermctl`.

A host defined this way works wherever a remote name does: File ▸ Attach Remote…, Open Remote Window…, New Remote Session…, `agtermctl zmx tree|attach`, `window remote open`, `server install`.

## Requirements

- agterm for Windows 0.45.6 or later.
- The .NET Framework 4 `csc.exe` that ships with Windows, to build `remote-line.exe` once. The source is C#, which the cookbook CI does not lint.
- One ssh client: Windows OpenSSH (`ssh.exe`), ssh inside a WSL distribution, or PuTTY's `plink.exe`.
- Key authentication to the host (an agent, a key file, Pageant or a saved PuTTY session): agterm's calls run without a console, so a password prompt cannot be answered.

## Setup

Install the skill by copying this folder, `SKILL.md` and `remote-line.cs` together, into your agent's skills directory, for example `%USERPROFILE%\.claude\skills\windows-remote-hosts`. Or do it by hand: build the wrapper,

```powershell
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /out:"$env:USERPROFILE\.config\agterm\remote-line.exe" remote-line.cs
```

and add a line to `%USERPROFILE%\.config\agterm\remote.properties`:

```
box = "C:\\Users\\me\\.config\\agterm\\remote-line.exe" ssh {tty} agterm@box.lan --
```

## Usage

Ask the agent: "add my server box.lan to agterm over plink". Or use a line you wrote:

```powershell
agtermctl server install box
agtermctl window remote open box
```

Other clients, after the `remote-line.exe` path:

```
wsl.exe -d Ubuntu -e ssh {tty} agterm@box.lan --
plink -batch {tty} -load box --
```

## How it works

agterm runs a defined remote's command words followed by the remote command as separate words: `/bin/sh -c SCRIPT`, a pane's `/usr/bin/env … zmx attach …`, or `cmd /d /c LINE` for a Windows host. `wsl.exe` and `docker exec` pass those on as they are, but ssh and plink join them with spaces into one line for the login shell, which would split the script apart. `remote-line.exe` takes everything after `--`, quotes it into one POSIX line (a `cmd` line goes in double quotes, which cmd and PowerShell both read), and runs the client with it.

A pane's attach runs in a ConPTY and needs a pty; every other call runs on pipes. ssh's `-t` asks for a pty only on a console, but plink's forces one even on pipes, so `{tty}` becomes `-t` only when the wrapper's stdin is a console, as `docker-tty.exe` does in [container-remote-host](../container-remote-host/).

## Limits

- No password or interactive host-key prompt: set up keys and accept the host key once from a terminal first, or pin it (plink `-hostkey`).
- `agtermctl`'s `-p`, `-i` and `-J` are refused for a defined name; those options go into the line.
- A Linux account's login shell must be POSIX.
- No connection sharing or `-L` forward: every call opens its own ssh connection, and a loopback page opens at its own port.
