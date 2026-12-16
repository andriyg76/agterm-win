# Windows container remote host

Bring up a Windows container with agterm-server for Windows in it and open it in agterm for Windows as a remote host, with a shell already running in it.

Author: [@andriyg76](https://github.com/andriyg76)

<img src="screenshot-agent.png" alt="Claude Code's summary after bringing agterm-winbox up with box-up.ps1" width="604">
<img src="screenshot-window.png" alt="The agterm-winbox remote window with cmd in C:\work" width="604">

## What it does

`box-up.ps1` takes a Windows container from nothing to an open remote window:

1. `docker build` makes an image from Windows Server Core with the release's agterm-server for Windows unpacked in it, and `docker run` starts it with this recipe's `work` folder mounted at `C:\work`.
2. `agterm-server.exe install` moves the server into place in the container and starts it.
3. It names the container in `remotes.conf` as a `cmd` record and opens its remote window, and a fresh window gets a session in `C:\work`.

Run it again and it reuses everything: the running container, the installed server, the record. A stopped container is started again, and its server with it. The container's sessions keep running while the window is closed and while agterm is not running, until the container stops.

Use it for a tool chain kept apart from the PC: a pinned Visual Studio Build Tools, an old SDK, a Windows-only CLI an agent should not install on your own machine.

## Requirements

- agterm for Windows 0.47.1 or later, which reaches a Windows host only through its `agterm-sh.exe` and reads `cmd` records from `remotes.conf`.
- Docker Desktop switched to Windows containers (its tray menu, *Switch to Windows containers…*), which needs Windows 10 or 11 Pro or Enterprise with the Containers and Hyper-V features.
- About 6 GB of disk for the Server Core image.

## Setup

Copy the folder anywhere, for example `$HOME\agterm-winbox`. Optional variables:

- `AGT_WINBOX`: the container's name and host name (default `agterm-winbox`). A second name gives a second box.
- `AGT_WINBOX_WORK`: the folder mounted at `C:\work` (default `work` beside the script).
- `AGT_WINBOX_VERSION`: the agterm-server release built into the image (default `0.47.1`). Keep it at your agterm's version.
- `AGTERMCTL`: the `agtermctl` to run (default the one on PATH).

The image's base is `mcr.microsoft.com/windows/servercore:ltsc2025`. For another one, or for an ARM64 PC, build it yourself first with `docker build -t agterm-winbox --build-arg BASE=… --build-arg ARCH=aarch64 .` in the folder.

## Usage

From a PowerShell prompt or an agterm pane:

```powershell
powershell -ExecutionPolicy Bypass -File $HOME\agterm-winbox\box-up.ps1
```

It prints the remote window's id. The box is then in File ▸ Open Remote Window… as well. To stop it, `docker stop agterm-winbox`; to delete it, `docker rm -f agterm-winbox`.

## How it works

agterm for Windows installs nothing on a Windows host: it reaches one through the `agterm-sh.exe` that agterm-server for Windows ships, which runs each remote command the way `/bin/sh -c` does on Linux. The record is

```toml
[remote.agterm-winbox]
cmd = 'docker exec -i {tty} agterm-winbox "C:\Users\ContainerAdministrator\.local\lib\agterm-server\agterm-sh.exe" -c {cmd}'
```

where agterm puts `-t` for `{tty}` in a pane's attach only, since that runs in a ConPTY and every other call runs on pipes, where `-t` fails.

A Windows container has no Task Scheduler running for its user, so `agterm-server.exe install` starts the server as a detached process, which outlives the `docker exec` that started it but not the container. The container's own process is only a wait; when it restarts, `box-up.ps1` runs `agterm-server.exe start` in it again.

`docker exec` into a Windows container does not find a program by a relative path, whatever `-w` says, so every path in the script is absolute. Server Core runs `docker exec` as `ContainerAdministrator`, which is why the server lives in that profile.

## Limits

- `docker rm` deletes the container, and with it every running session, the installed server and everything outside the `work` folder. Run `box-up.ps1` again for a new one.
- Restarting the container ends every session in it, and the server stays down until `box-up.ps1` (or `agterm-server.exe start` through `docker exec`) runs again.
- On a Windows 11 PC the container runs under Hyper-V isolation, a small VM of its own, so it starts in tens of seconds and holds its memory while it runs.
- `box-up.ps1` adds the box's record to `remotes.conf` and never changes a record that is already there. If it creates the file, agterm for Windows does not add its line per WSL distribution, since it writes that only when the file is missing.
- Docker Desktop runs either Linux or Windows containers at a time: while it is switched to Windows containers, [container-remote-host](../container-remote-host/)'s Linux box is not reachable.
