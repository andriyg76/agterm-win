# wsl-sim: a WSL distribution in Docker

Reproduces, on any Docker host, how a WSL2 Ubuntu with `systemd=true` starts agterm-server's user manager,
so the #143 wait and the hidden user bus (`UserManagerState.busHidden`, install exit 4) can be hit on demand.
`docker-remote` stays the clean Linux remote; this one is the WSL one.

| WSL | here |
|-----|------|
| no user until the first interactive launch's OOBE; a launch before it runs as root | `wsl-oobe`, run by `wsl-enter` on a tty launch with no command, or by `--install --user` |
| a launch opens the user's login session (`login -f`), no lingering | `wsl-session@<user>`, a `PAMName=login` unit every launch starts |
| the first `wsl.exe` boots the distribution and runs its command before the user manager is up | the launch starts a stopped container and does not wait |
| WSLg binds its runtime dir over `/run/user/<uid>`, racing logind's tmpfs | `wslg@<user>`, ordered by `WSLG` in `/etc/wsl-sim.conf` |
| `wsl.exe` sets `XDG_RUNTIME_DIR` (with a trailing slash), `WSL_DISTRO_NAME`, `WAYLAND_DISPLAY`… and opens no PAM session for the command | `wsl-enter` through `setpriv` |

`WSLG` picks the outcome: `after` always hides the bus, `before` and `off` never do, `race` (default) does on roughly
half the boots (4 of 10 in the first run). In `before`, logind finds `/run/user/<uid>` already mounted and keeps it, so
the bus is created inside WSLg's dir. The OOBE user gets passwordless sudo, unlike Ubuntu's.

```bash
./wsl-sim --install agterm-wsl --user agterm   # builds the image once; omit --user to get the OOBE prompt
./wsl-sim -d agterm-wsl -e id                  # wsl.exe -d agterm-wsl -e id
./wsl-sim --status agterm-wsl                  # mounts on /run/user/1000 and agterm-win's probe answer
./wsl-sim --set agterm-wsl WSLG=after && ./wsl-sim -t agterm-wsl   # applies at the next launch
for i in $(seq 10); do ./wsl-sim -t agterm-wsl; ./wsl-sim -d agterm-wsl -e true; sleep 4; ./wsl-sim --status agterm-wsl | grep probe; done | sort | uniq -c
./wsl-sim --unregister agterm-wsl
```

On a Linux or macOS host, a remote is `agterm-wsl = /path/to/wsl-sim -d agterm-wsl -e`, the shape of a WSL one.
On Windows, with the container running: `agterm-wsl = docker-tty.exe exec -i wsl-sim-agterm-wsl /usr/local/sbin/wsl-enter -e`
(`docker-tty.exe` is `docker-remote\DockerTty.cs`); it does not boot a stopped container.
