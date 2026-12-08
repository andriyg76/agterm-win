---
name: windows-remote-hosts
description: Add an ssh host to agterm for Windows as a remote.properties line, through the ssh client the user picks (Windows OpenSSH, ssh inside a WSL distribution, or PuTTY's plink). Use when the user on Windows says "add an ssh host to agterm", "connect agterm to my server", "attach a session from host X", "use plink with agterm", "open a remote window for user@host", or names an ssh destination agterm says is not defined in remote.properties.
---

# Remote hosts for agterm for Windows

agterm for Windows reaches every remote through a `remote.properties` line, `NAME = COMMAND`; it has no
`remotes.conf` and no ssh client of its own, so the user picks the transport. agterm appends the remote command
to the line's words. ssh-style clients hand those words to the remote login shell as one line, so the line runs
them through `remote-line.exe`, built from `remote-line.cs` beside this skill, which quotes them into one.

## Find the file

`%USERPROFILE%\.config\agterm\remote.properties`, or `<AGTERM_STATE_DIR>\config\remote.properties` when agterm
runs on a state directory of its own. One `NAME = COMMAND` per line; `#` starts a comment; write a backslash as
`\\` and quote a word holding spaces. agterm rereads it on the next remote command and never rewrites a line.
Add lines; never change one you did not write without asking.

## Build remote-line.exe once

```powershell
& "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /out:"$env:USERPROFILE\.config\agterm\remote-line.exe" remote-line.cs
```

## Pick the transport

Ask which client the user wants; check it is there first:

| client | check | line |
| --- | --- | --- |
| Windows OpenSSH | `where ssh` | `box = "C:\\Users\\me\\.config\\agterm\\remote-line.exe" ssh {tty} agterm@box.lan --` |
| ssh in WSL | `wsl -l -q` | `box = "…\\remote-line.exe" wsl.exe -d Ubuntu -e ssh {tty} agterm@box.lan --` |
| PuTTY plink | `where plink` | `box = "…\\remote-line.exe" plink -batch {tty} -load box --` |

- The line ends with `--`: agterm's words follow it.
- `{tty}` becomes `-t` only for a pane's attach, which needs a pty; every other call runs on pipes. Never write a
  bare `-t` or `-tt`: plink's forces a pty even on pipes.
- Calls run without a console, so a password or host-key prompt cannot be answered. Use a key: ssh's agent or
  `-i FILE` (or the host's block in `~/.ssh/config`), plink's Pageant or a saved PuTTY session (`-load`). Accept the
  host key once from a terminal first, or pin it: plink `-hostkey SHA256:…`.
- Port, identity and jump options go into the line (`ssh {tty} -p 2222 -i C:\\keys\\box agterm@127.0.0.1 --`),
  not into `agtermctl`'s `-p`/`-i`/`-J`, which a defined name refuses.
- A Linux account's login shell must be POSIX; a Windows host answers in cmd or PowerShell.

## Check it

```powershell
agtermctl server install box   # agterm-server on the host, if it has none
agtermctl zmx tree box         # its sessions
agtermctl window remote open box
```

A failure prints the client's own message (`Permission denied`, `Host key verification failed`,
`Cannot confirm a host key in batch mode`): fix the key or host key, not the line.

## A one-off host

agterm reaches only names the file defines. For a host the user wants once, add a line named after it with the
transport they pick, use it, and offer to remove the line afterwards.
