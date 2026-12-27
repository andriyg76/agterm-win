---
name: windows-remote-hosts
description: Edit agterm for Windows' remotes.conf - add, change or remove a server host reached over Windows OpenSSH, PuTTY's plink, WSL, docker, a container on an ssh host, or a command of the user's own, and set defaults for a type. Use when the user on Windows says "add an ssh host to agterm", "connect agterm to my server", "add my WSL distribution / container to agterm", "use plink with agterm", "run docker as user X for agterm", "change how agterm reaches host X", "remove remote X", or names a host agterm says is neither defined in remotes.conf nor an ssh destination.
---

# Edit remotes.conf for agterm for Windows

`remotes.conf` lists the server hosts agterm for Windows reaches: hosts running agterm-server, or a Mac in Live sessions
mode. Each one appears in File ▸ Open Remote Window…, New Remote Session… and Attach Remote…, and in
`agtermctl window remote open|zmx tree|server install NAME`. A name with no record is run as `ssh {tty} NAME {cmd}` with
Windows OpenSSH; a record lets the user pick another transport or options. A plain terminal to a host is not a remote; it belongs in a launch profile, which can reuse a record:
`Work = remote:work` in `profiles.properties` beside this file.

## Find the file

`%USERPROFILE%\.config\agterm\remotes.conf`, or `<AGTERM_STATE_DIR>\config\remotes.conf` when agterm runs on a state
directory of its own. File ▸ Settings ▸ Edit Remotes… opens it. agterm reads it again on the next remote command.
Edit only this file: at launch agterm moves an old `remote.properties` in and keeps it as `remote.properties.migrated`,
and converts a macOS-format `remotes.conf` the same way, kept as `remotes.conf.mac`; it reads neither afterwards.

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

A docker record can say how its container is made, so agterm creates it with `docker run -dit` when missing and
starts it when stopped. The image must already be prepared (see Prepare the host): `create` makes no user and installs
nothing.

```toml
[remote.dev]
docker = 'dev'
on = 'work'
create.image = 'agterm-box'
create.user = 'agterm'
create.workdir = '/home/agterm'
create.mounts = ['/srv/dev:/home/agterm/src']
create.ports = ['18080:3000']
create.env = ['XDG_RUNTIME_DIR=/run/user/2000']
create.args = ['--privileged', '--cgroupns=private', '--tmpfs', '/run', '--tmpfs', '/run/lock']
forward = ['8080:18080']
```

`create.user`, `workdir` and `env` become `docker exec`'s `-u`, `-w` and `-e` on every command agterm runs there;
`create.args` go to `docker run` only, before the image. With `on`, the mounts and the `create.ports` HOST side name
the ssh host's paths and ports; `forward` then brings a host port to this PC.
File ▸ Recreate Container… or `agtermctl server recreate dev` replaces the container; ask before running it, since
anything outside the mounts is lost.

## Prepare the host

agterm-win downloads the agterm-server release from GitHub on this PC and sends it to the host, so the host needs no
network access. Every Linux host needs bash and tar, and its account bash, zsh or fish as the login shell. The server
keeps running across restarts only as a systemd user unit with lingering, which the install enables; where pid 1 is not
systemd it runs as a detached process, which nothing restarts until the next connection starts it again.
A Windows host or a Windows container gets nothing from agterm-win: `server install` refuses one, so the next paragraph
applies.

**A Windows host or container.** Install agterm-server there by hand from the release's
`agterm-server-<version>-agw-windows-<arch>.zip`: unpack it into `%USERPROFILE%\.local\lib\agterm-server.new` and run
its `agterm-server.exe install`, which moves it into `.local\lib\agterm-server` and starts it. On a PC someone signs
in to, install also starts the server's notification-area icon (`agterm-server-tray.exe`), which shows its state, starts,
stops and restarts it, lists who is connected and pairs phones; `install --no-icon` leaves it out, and an install over ssh
leaves it to the next sign-in. `agterm-server.exe autostart --off` (or `--on`) turns its start at sign-in off or on,
as the icon's switch does. `agterm-server.exe uninstall` removes it again, keeping its state, its sessions'
programs and the phones. agterm reaches it only
through its `agterm-sh.exe -c {cmd}`. On a PC over ssh, that PC's sshd takes `agterm-sh.exe` as its DefaultShell (the
iPhone setup on the site shows the two registry values) and an `ssh` record works as it is. A Windows container needs a
`cmd` record, with the profile of the account `docker exec` runs as (`ContainerAdministrator` by default):

```toml
[remote.win-tools]
cmd = 'docker exec -i {tty} win-tools "C:\Users\ContainerAdministrator\.local\lib\agterm-server\agterm-sh.exe" -c {cmd}'
```

The cookbook's `windows-container-remote-host` does all of this: its `box-up.ps1` builds a Server Core image with the
server in it, installs it, writes that record and opens the window. Every path given to `docker exec` in a Windows
container is absolute: a relative one is not found, whatever `-w` says.

**WSL.** `wsl -d NAME -e` runs as the distribution's default user, whose server and sessions they become; a fresh
distribution asks for that user at its first start, so open it once from a terminal first. For a lasting server, check `/etc/wsl.conf` has
`[boot]` `systemd=true`; if the user agrees to add it, it takes effect after `wsl --terminate NAME`. WSLg sometimes
mounts its folder over `/run/user/<uid>` and hides the systemd user bus: agterm-win repairs that itself, except on
systemd 249 or older (Ubuntu 22.04), where its notice offers Restart WSL.

**Docker.** `docker exec` opens no login session, so the image must already have everything a login would set up:
- the account `create.user` or `-u` names, with a fixed uid (`useradd -m -u 2000 -s /bin/bash agterm`); a stock image
  has none, and every command then fails with `unable to find user`;
- for a lasting server, systemd as pid 1 (`systemd systemd-sysv dbus libpam-systemd`), the account marked lingering
  (`touch /var/lib/systemd/linger/agterm`), and on Docker Desktop `systemd-binfmt.service` masked, since that kernel is
  shared with WSL;
- that container then runs with `--privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock`, and every command
  needs `XDG_RUNTIME_DIR=/run/user/<uid>`, without which `systemctl --user` fails with "No medium found".
The cookbook's `container-remote-host` Dockerfile is such an image: `docker build -t agterm-box <its folder>`.
For a container started by hand, put `-u`, `-w` and `-e XDG_RUNTIME_DIR=…` in the record's `args`; for one agterm
creates, in `create.user`, `create.workdir`, `create.env` and `create.args` as in the example above.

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

## Check it

```powershell
agtermctl server probe work        # what the host is and what an attach would do
agtermctl server install work      # agterm-server on the host, if it has none
agtermctl zmx tree work            # its sessions
agtermctl window remote open work
```

agterm reports a record it cannot read in its log (`agterm-win.log`, "remotes.conf line N"). A failure prints the
client's own message (`Permission denied`, `Host key verification failed`): fix the key or host key, not the record.

A host used once needs no record when Windows OpenSSH reaches it as it is: agterm runs a name the file does not define
as `ssh {tty} NAME {cmd}`.
