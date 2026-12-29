# Windows gate

The WSL and Docker integration cases need WSL2 and Linux containers, which GitHub's Windows VMs cannot run: they are
already nested. Hosted `windows.yml` skips them. `agterm-windows/tests/integration/gate.ps1` runs them by hand on a
Windows box against a build that already exists; it builds nothing and is no CI job.

## Running it

From a checkout of this repository on the box, in PowerShell 7:

```powershell
.\agterm-windows\tests\integration\gate.ps1 -Build 46158804275        # a windows.yml run's ci-portable-x64 (id or URL)
.\agterm-windows\tests\integration\gate.ps1 -Build v0.44.1.11         # a release's *-x64-portable.zip
.\agterm-windows\tests\integration\gate.ps1 -App $env:TEMP\stage      # a local stage.ps1 output, this checkout's cases
```

- By default it runs only the remote-window cases hosted CI skips: `docker-remote`, `docker-remote-tint-ui`, `docker-server-panes`, `docker-server-detach`, `docker-server-pickers`, `docker-server-default-folder`, `docker-server-phone-held`, `docker-server-phone-pair`, `docker-attach-remote`, `docker-install-fails`,
  `docker-server-older-asks`, `docker-server-suffix-asks`, `wsl-sim-heal`, `overlay-server-program` and `overlay-server-html`. Every other case runs in hosted CI, and its
  result there is the one that counts. `-Case` takes `run.ps1` wildcards to run others, for example `-Case wsl-*`.
- `-NoServerGate` leaves out `wsl-server-gate.ps1`, which runs `wsl-ensure-live`, `wsl-phone-held`, `wsl-local-agent-target` and `wsl-local-agent-off` on the gate's distribution (`-Cases` picks some).
- The cases come from the build's own commit, unpacked beside the build, so they match it and the checkout is left as it is.
- The gate fails when any case fails or skips, since `run.ps1` counts a skip as a pass.
- `gate-summary.md` under `-Results` (default `%TEMP%\agterm-gate-results`) is the result as the PR records it.

## Its own distribution

The gate never uses a distribution someone works in. Each run imports a fresh one named `agterm-gate-<timestamp>`
from Ubuntu's WSL rootfs (`gate-wsl.ps1`), boots systemd with a lingering `agterm` user, installs agterm-server with
the tested build's `agtermctl`, and passes the name to the cases as `AGTERM_WIN_GATE_WSL`.
It waits for the user manager rather than its bus, which WSLg's mount over `/run/user/<uid>` can hide until the
install's `heal-user-manager` restores it.
It is unregistered when the run ends, and any `agterm-gate-*` a killed run left behind is removed at the start of the
next. The script refuses every other name. The rootfs is cached under `%LOCALAPPDATA%\agterm-gate` and downloaded again
only when Ubuntu's `SHA256SUMS` changes.
A build whose cases predate this is refused, since its `wsl-at-launch-unseeded` starts a server in the first listed
distribution.

## Box

- Windows 11 x64 with virtualization on; a VM needs nested virtualization.
- PowerShell 7, Git for Windows and the GitHub CLI (`gh`), signed in, to download a build.
- WSL2; no distribution needs to be set up, and the box's own ones are left alone.
  Network access to `cloud-images.ubuntu.com` and to the agterm-server release download.
- Docker Desktop on the WSL2 backend in Linux containers mode.
- An unlocked interactive desktop while it runs: the cases open real windows and send keys to them.

The project's box is the Azure VM `winx64` in `rg-winarm`. `scripts/azure-vm.sh start` boots it and waits for RDP;
`scripts/azure-vm.sh stop` deallocates it, which must follow every session since a running VM is billed.
The script reads the service principal from `AZ_APP_ID`, `AZ_SECRET`, `AZ_TENANT` and the IP from `AZ_VM_HOST`.
A Claude cloud session reaches the box only through the Azure API: its proxy allows no SSH or RDP.

```bash
scripts/azure-vm.sh gate v0.45.1 docker-remote   # a -Build value, optional comma-separated -Case names, optional ref
scripts/azure-vm.sh gate-status                  # exit 0 passed, 1 failed, 3 running, 4 none started
```

Run Command executes as SYSTEM, which sees neither the per-user Docker Desktop and WSL distributions nor a desktop,
so `gate` registers `gate.ps1` as the `agterm-gate` scheduled task in `AZ_VM_USER`'s session and returns.
That session must be signed in and unlocked: the box signs `andrij_hu` in by autologon at boot.
The task starts Docker Desktop there first when its Linux engine does not answer, since a per-user install does not start with that session.
Its `gate.ps1` comes from its own clone in `%LOCALAPPDATA%\agterm-gate\remote\checkout` at the given ref (`master`
by default), never from a checkout someone works in.
It refuses while another gate runs, whose gate distribution it would remove.
It waits for the box's heavy and console locks before Docker and the cases start; `gate-status` shows who holds it.
The log and results land in `%LOCALAPPDATA%\agterm-gate\remote`.
`run <script.ps1>` executes any other PowerShell as SYSTEM.

### Heavy jobs

Several agent sessions share the box, which has 2 vCPU and 8 GB: one Swift build already holds the CPU.
`scripts/azure-vm/heavy.ps1` runs one heavy job at a time across them: a build, a test run, a gate.
`-Lock console` is a separate lock for what drives the console desktop (an integration case, a test app left running, a
build tried by hand), so one such job runs beside one build; a gate takes both (`-Lock both`).

```powershell
<clone>\scripts\azure-vm\heavy.ps1 -Owner <session> -Job "<what>" -Script <job.ps1> -Arguments @(...) [-Lock heavy|console|both]
<clone>\scripts\azure-vm\heavy.ps1 -Status   # the holder and who waits, per lock
```

The lock is `C:\ProgramData\agterm-heavy\lock`, a file held open with no sharing, so a killed job releases it.
Every gate copies its `heavy.ps1` to `C:\ProgramData\agterm-heavy\`, which any session can call without a clone.

### Clones on the box

Each session that builds or tests on the box works in its own clone at `%USERPROFILE%\src\<session>` (for example
`C:\Users\andrij_hu\src\agterm-ci`), never in a drive root such as `C:\<name>`. `%USERPROFILE%\src` is excluded from
Defender scans, so a build there does not share the 2 vCPU with `MsMpEng`; a root folder is scanned and clutters `C:\`.
Remove the clone when the session's work is merged.

## When a run is needed

A PR or issue whose change reaches WSL, the agterm-server install or start, `remotes.conf` remotes, Docker remotes,
server panes, or server overlays and presentation needs a gate run before merge or close; `AGENTS.md` says how its result
is recorded.
