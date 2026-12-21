# Container remote host

Bring up a Linux container with docker compose and open it in agterm as a remote host, with a shell already running in it.

Author: [@andriyg76](https://github.com/andriyg76)

<img src="screenshot-agent.png" alt="Claude Code's summary after bringing a box named shop up with box-up.ps1 on agterm for Windows" width="604">
<img src="screenshot-window.png" alt="The shop box's remote window with a shell in ~/work" width="604">

## What it does

`box-up.sh` (macOS) or `box-up.ps1` (agterm for Windows) takes a container from nothing to an open remote window:

1. `docker compose up` builds and starts the container: Ubuntu LTS with systemd, a user `agterm`, and this recipe's `work` folder mounted at `/home/agterm/work`.
2. `agtermctl server install` puts agterm-server in it.
3. `agtermctl window remote open` opens the container's window, and a fresh window gets a session in `~/work`.

Run it again and it reuses everything: the running container, the installed server, the open window. The container's sessions keep running while the window is closed and while agterm is not running, until the container stops.

## Requirements

- macOS: agterm 0.42.0 or later, which shipped agterm-server and `server install`.
- Windows: agterm for Windows 0.46.2 or later, which reads typed `docker` records from `remotes.conf`.
- Docker Desktop running Linux containers, with `docker compose`.
- macOS: an ssh key pair (`~/.ssh/id_ed25519.pub` by default).

Verified on agterm for Windows 0.47.2 with agterm-server 0.47.2 and Claude Code 2.1.353 in the box.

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

On Windows nothing else is needed: `box-up.ps1` names the box in `remotes.conf` itself.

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

## An agent in the box

`server install` also installs the agterm skill and the status hooks of every agent it finds in the box. One you install later gets them from a second run, in a session of the box's window:

```sh
curl -fsSL https://claude.ai/install.sh | bash
claude            # sign in once; the login stays in the container
agterm-server install-hooks
```

Then an agent started in a session of the box finds the skill, drives that session with `agtermctl`, and its row shows working, waiting and done as a local one does.

## How it works

agterm-server keeps running and restarts only as a systemd user unit. In a plain `ubuntu` image, whose pid 1 is not systemd, the installer starts it as a detached process instead, which nothing restarts after it dies or the container restarts. The image therefore boots systemd as pid 1 and marks `agterm` as lingering, which makes systemd start that user's manager at boot. systemd as pid 1 needs `privileged`, a private cgroup namespace and a tmpfs `/run`, which `compose.yaml` sets. Each script waits for the user manager's socket before installing.

On macOS the way in is ssh, so the container runs sshd on a loopback port. `box-up.sh` copies the public key in on each run. The container gets new host keys each time it is recreated, so the Host block keeps them in a file of their own, which the script empties first.

agterm for Windows reaches the box without ssh, through a `docker` record in `remotes.conf`: every remote command becomes `docker exec -i … /bin/sh -c SCRIPT`, and a pane's attach gets `-t` as well, since it runs in a ConPTY while every other call runs on pipes, where `-t` fails. The record's `args` run it as `agterm` and pass `XDG_RUNTIME_DIR`, since `docker exec` opens no login session, and without it `systemctl --user` fails with "No medium found".

## Limits

- The container runs privileged, so a process in it can reach the host's devices. Run only what you would run on the host.
- `docker compose down` deletes the container, and with it every running session, the installed server and everything outside the `work` folder. A recreated container starts empty: run `box-up` again.
- `box-up.ps1` adds the box's record to `remotes.conf` and never changes a record that is already there, one an earlier version wrote through `docker-tty.exe` included: replace that one with the `docker` record by hand. If it creates the file, agterm for Windows does not add its line per WSL distribution, since it writes that only when the file is missing.
- agterm for Windows killed rather than quit (a crash, Task Manager) leaves the box's panes covered after it starts again, since the old `docker exec` attaches stay in the container ([#851](https://github.com/andriyg76/agterm-win/issues/851)). Press a key on the cover, or run `agtermctl session lead`.
- It builds a Linux container only. For a Windows container, see [windows-container-remote-host](../windows-container-remote-host/).
