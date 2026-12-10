---
name: windows-remote-hosts
description: Edit agterm for Windows' remotes.conf - add, change or remove a server host reached over Windows OpenSSH, PuTTY's plink, WSL, docker, a container on an ssh host, or a command of the user's own, and set defaults for a type. Use when the user on Windows says "add an ssh host to agterm", "connect agterm to my server", "add my WSL distribution / container to agterm", "use plink with agterm", "run docker as user X for agterm", "change how agterm reaches host X", "remove remote X", or names a host agterm says is not defined in remotes.conf.
---

# Edit remotes.conf for agterm for Windows

`remotes.conf` lists the server hosts agterm for Windows reaches: hosts running agterm-server, or a Mac in Live sessions
mode. Each one appears in File ▸ Open Remote Window…, New Remote Session… and Attach Remote…, and in
`agtermctl window remote open|zmx tree|server install NAME`. agterm has no ssh client of its own, so the user picks the
transport. A plain terminal to a host is not a remote; it belongs in a launch profile, which can reuse a record:
`Work = remote:work` in `profiles.properties` beside this file.

## Find the file

`%USERPROFILE%\.config\agterm\remotes.conf`, or `<AGTERM_STATE_DIR>\config\remotes.conf` when agterm runs on a state
directory of its own. File ▸ Settings ▸ Edit Remotes… opens it. agterm reads it again on the next remote command.

## Format

Strict TOML. Each host is a `[remote.NAME]` table, listed in menu order, with exactly one type key whose value is
the target:

| type key | target | command agterm runs |
| --- | --- | --- |
| `ssh` | destination or `~/.ssh/config` Host | `ssh {tty} [args] TARGET [args_after] {cmd}` |
| `putty` | saved PuTTY session | `plink -batch {tty} -load [args] TARGET [args_after] {cmd}` |
| `wsl` | distribution | `wsl.exe -d [args] TARGET -e` |
| `docker` | container on this PC | `docker exec -i {tty} [args] TARGET [args_after]` |
| `cmd` | whole command | as written |

- **Overrides.** Any of `program`, `base` (the fixed flags after the program), `args` and `args_after` can be set on
  a record, or on every record of a type in `[defaults.TYPE]`. A record wins over defaults; `''` clears a value.
- **Values.** A value is a string split into words at spaces, with double quotes keeping one word, or a list of words.
- **Quoting.** Write strings in single quotes so Windows backslashes stay as written.
- **Placeholders.** `{tty}` becomes `-t` only for a pane's attach. `{cmd}` is agterm's command as one quoted word,
  needed by clients that join their arguments into a line (ssh, plink).

```toml
[defaults.putty]
program = 'C:\Program Files\PuTTY\plink.exe'

[remote.work]
ssh = 'work'

[remote.Ubuntu]
wsl = 'Ubuntu'

[remote.agbox]
docker = 'agbox'
args = '-u agterm -w /home/agterm -e XDG_RUNTIME_DIR=/run/user/2000'

[remote.work-app]
docker = 'app'
on = 'work'

[remote.lab]
cmd = 'C:\tools\mytool.exe connect lab {cmd}'
```

`on = 'NAME'` runs a docker record on the host of another `ssh` or `putty` record, through that record's transport:
`ssh {tty} work docker exec -i {tty} app {cmd}`.

`forward = ['8080:3000']` on an ssh, putty or docker-`on` record makes `127.0.0.1:8080` on this PC reach port 3000 on
that host (`'5433:db:5432'` reaches another machine from there). agterm keeps one `ssh -N` or `plink -N` for them while
the remote's window is open, so use it instead of `LocalForward` in `~/.ssh/config`, which Windows OpenSSH would bind
again on every remote command. For a container on that host, publish its port on the host and forward to that:
the record's `forward` is the second hop. `agtermctl window list --json` reports the tunnel as `remote.forward`.

A docker record can say how its container is made, so agterm creates it when missing and starts it when stopped:

```toml
[remote.dev]
docker = 'dev'
on = 'work'
create.image = 'ubuntu:24.04'
create.user = 'agterm'
create.workdir = '/home/agterm'
create.mounts = ['/srv/dev:/home/agterm/src']
create.ports = ['18080:3000']
create.env = ['TZ=UTC']
forward = ['8080:18080']
```

`create.user`, `workdir` and `env` also apply to every command agterm runs there. With `on`, the mounts and the
`create.ports` HOST side name the ssh host's paths and ports; `forward` then brings a host port to this PC.
File ▸ Recreate Container… or `agtermctl server recreate dev` replaces the container; ask before running it, since
anything outside the mounts is lost.

## Edit it

1. Read the file first, and keep every record and comment you did not write. Ask before changing or removing one.
2. Ask which transport the user wants, and check it is installed:
   - Windows OpenSSH: `where ssh`;
   - PuTTY: `where plink`, or ask for the path and set `program`;
   - WSL: `wsl -l -q` lists the distributions;
   - docker: `docker ps -a` lists the containers.
3. Choose NAME: letters, digits, `-`, `_` or `.`, unique in the file. It is what the menus show.
4. Put ssh ports, keys, users and jump hosts in `~/.ssh/config` (`Host work`, `Port`, `IdentityFile`, `ProxyJump`)
   rather than in `args`. For putty, put them in the saved session.
5. Append the record at the end of the file, or where the user wants it in the menu.

Calls run without a console, so a password or host-key prompt cannot be answered: use a key (ssh agent, `IdentityFile`,
Pageant or the saved session), and accept the host key once from a terminal first.

A Linux account's login shell must be POSIX; a Windows host answers in cmd or PowerShell.

## Check it

```powershell
agtermctl server probe work        # what the host is and what an attach would do
agtermctl server install work      # agterm-server on the host, if it has none
agtermctl zmx tree work            # its sessions
agtermctl window remote open work
```

agterm reports a record it cannot read in its log (`agterm-win.log`, "remotes.conf line N"). A failure prints the
client's own message (`Permission denied`, `Host key verification failed`): fix the key or host key, not the record.

## A one-off host

For a host the user wants once, write nothing: pass the command with the request, and NAME becomes that remote until
agterm exits.

```powershell
agtermctl window remote open box --line "ssh {tty} agterm@box.lan {cmd}"
agtermctl session new --remote box --remote-line "plink -batch {tty} -load box {cmd}"
```

`zmx tree|attach` and `server install|probe` take `--line` too. A name the file already defines with another command
is refused.
