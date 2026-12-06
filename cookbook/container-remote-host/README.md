# Container remote host

Bring up a Linux container with docker compose and open it in agterm as a remote host, with a shell already running in it.

Author: [@andriyg76](https://github.com/andriyg76)

## What it does

`box-up.sh` (macOS) or `box-up.ps1` (agterm for Windows) takes a container from nothing to an open remote window:

1. `docker compose up` builds and starts the container: Ubuntu LTS with systemd, a user `agterm`, and this recipe's `work` folder mounted at `/home/agterm/work`.
2. `agtermctl server install` puts agterm-server in it.
3. `agtermctl window remote open` opens the container's window, and a fresh window gets a session in `~/work`.

Run it again and it reuses everything: the running container, the installed server, the open window. The container's sessions keep running while the window is closed and while agterm is not running, until the container stops.

## Requirements

- macOS: agterm 0.42.0 or later, which shipped agterm-server and `server install`.
- Windows: agterm for Windows 0.45.6 or later, which shipped `server install --if-different`. The `docker exec` remote in `remote.properties` came earlier.
- Docker Desktop running Linux containers, with `docker compose`.
- macOS: an ssh key pair (`~/.ssh/id_ed25519.pub` by default).
- Windows: the .NET Framework 4 `csc.exe` that ships with Windows, to build `docker-tty.exe` once.

## Setup

Copy the folder anywhere, for example `~/agterm-box`. Optional variables:

- `AGT_BOX`: the container's name and host name (default `agterm-box`). A second name gives a second box.
- `AGT_BOX_WORK`: the folder mounted at `/home/agterm/work` (default `work` beside the scripts).
- `AGT_BOX_SSH_PORT`: the loopback port of the container's sshd (default `2222`).
- `AGT_BOX_KEY`: the public key `box-up.sh` authorizes (default `~/.ssh/id_ed25519.pub`).
- `AGTERMCTL`: the `agtermctl` to run (default the one on PATH).

On macOS, agterm reaches remote hosts over ssh, so add a host for the box to `~/.ssh/config`:

```
Host agterm-box
  HostName 127.0.0.1
  Port 2222
  User agterm
  UserKnownHostsFile ~/.ssh/known_hosts.agterm-box
  StrictHostKeyChecking accept-new
```

On Windows nothing else is needed: `box-up.ps1` names the box in `remote.properties` itself.

## Usage

macOS:

```sh
~/agterm-box/box-up.sh
```

Windows, from a PowerShell prompt or an agterm pane:

```powershell
powershell -ExecutionPolicy Bypass -File $HOME\agterm-box\box-up.ps1
```

Each prints the remote window's id. To add the box to File ▸ Open Remote Window…, add `agterm-box` to `remotes.conf`. To stop it, run `docker compose -p agterm-box down` in the folder.

## How it works

agterm-server runs only as a systemd user unit, and its installer needs `systemctl --user` and `loginctl`. A plain `ubuntu` image has neither, so the installer fails with "lingering is off". The image therefore boots systemd as pid 1 and marks `agterm` as lingering, which makes systemd start that user's manager at boot. systemd as pid 1 needs `privileged`, a private cgroup namespace and a tmpfs `/run`, which `compose.yaml` sets. Each script waits for the user manager's socket before installing.

On macOS the way in is ssh, so the container runs sshd on a loopback port. `box-up.sh` copies the public key in on each run. The container gets new host keys each time it is recreated, so the Host block keeps them in a file of their own, which the script empties first.

agterm for Windows reaches the box without ssh, through a `remote.properties` line: every remote command becomes `docker exec … /bin/sh -c SCRIPT`. The line runs as `agterm` and passes `XDG_RUNTIME_DIR`, since `docker exec` opens no login session, and without it `systemctl --user` fails with "No medium found". A pane's attach runs in a ConPTY and needs `docker exec -t`, while every other call runs on pipes, where `-t` fails. `docker-tty.exe` makes that choice per call, as `wsl.exe` does for itself.

## Limits

- The container runs privileged, so a process in it can reach the host's devices. Run only what you would run on the host.
- `docker compose down` deletes the container, and with it every running session, the installed server and everything outside the `work` folder. A recreated container starts empty: run `box-up` again.
- `box-up.ps1` adds the box's line to `remote.properties` and never changes a line it did not write. If it creates the file, agterm for Windows does not add its line per WSL distribution, since it writes that only when the file is missing.
- On agterm for Windows, run `box-up.ps1` while a local window is active. While another remote's window is active, agterm for Windows refuses to open the box (#390).
- Windows containers do not work as remote hosts yet: they need agterm-server for Windows.
