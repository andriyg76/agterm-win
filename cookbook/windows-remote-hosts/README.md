# Windows remote hosts

Reach ssh hosts from agterm for Windows through the ssh client you choose (Windows OpenSSH, ssh inside a WSL distribution, or PuTTY's plink), each as a `remote.properties` line an agent can write for you.

Author: [@andriyg76](https://github.com/andriyg76)

## What it does

agterm for Windows reaches remotes through `remote.properties` lines, `NAME = COMMAND`, and has no ssh client or `remotes.conf` of its own. This recipe makes an ssh host one of those lines. Its `SKILL.md` teaches a coding agent to ask which client you use, write the line, and check it with `agtermctl`.

A host defined this way works wherever a remote name does: File ▸ Attach Remote…, Open Remote Window…, New Remote Session…, `agtermctl zmx tree|attach`, `window remote open`, `server install`.

## Requirements

- agterm for Windows 0.46.0 or later, which reads `{tty}` and `{cmd}` in a `remote.properties` line.
- One ssh client: Windows OpenSSH (`ssh.exe`), ssh inside a WSL distribution, or PuTTY's `plink.exe`.
- Key authentication to the host (an agent, a key file, Pageant or a saved PuTTY session): agterm's calls run without a console, so a password prompt cannot be answered.

## Setup

Install the skill by copying `SKILL.md` into your agent's skills directory, for example `%USERPROFILE%\.claude\skills\windows-remote-hosts\SKILL.md`. Or add a line to `%USERPROFILE%\.config\agterm\remote.properties` by hand:

```
box = ssh {tty} agterm@box.lan {cmd}
```

## Usage

Ask the agent: "add my server box.lan to agterm over plink". Or use a line you wrote:

```powershell
agtermctl server install box
agtermctl window remote open box
```

For a host you need once, pass the line with the request instead of writing it (agterm for Windows 0.46.0 or later):

```powershell
agtermctl window remote open box --line "ssh {tty} agterm@box.lan {cmd}"
```

Lines for the other clients:

```
box = wsl.exe -d Ubuntu -e ssh {tty} agterm@box.lan {cmd}
box = plink -batch {tty} -load box {cmd}
```

## How it works

agterm runs a line's words with the remote command it needs at that moment: `/bin/sh -c SCRIPT` for a listing or a probe, `/usr/bin/env … zmx attach …` for a pane, `cmd /d /c LINE` for a Windows host. Without `{cmd}` it appends those as separate words, which `wsl.exe -e` and `docker exec` pass on as they are. ssh and plink instead join their arguments with spaces into one line for the login shell, which would split the script apart, so `{cmd}` puts the whole command there as one POSIX-quoted word (a `cmd` line in double quotes, which cmd and PowerShell both read). The command differs on every call, which is why the line cannot carry the quotes itself.

A pane's attach runs in a ConPTY and needs a pty; every other call runs on pipes. ssh's `-t` asks for a pty only on a console, but plink's forces one even on pipes, so `{tty}` becomes `-t` on a pane's attach and nothing on the other calls.

## Limits

- No password or interactive host-key prompt: set up keys and accept the host key once from a terminal first, or pin it (plink `-hostkey`).
- `agtermctl`'s `-p`, `-i` and `-J` are refused for a defined name; those options go into the line.
- A Linux account's login shell must be POSIX.
- No connection sharing or `-L` forward: every call opens its own ssh connection, and a loopback page opens at its own port.
