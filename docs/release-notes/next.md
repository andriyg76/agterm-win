## New features

- **One remotes.conf for every host** (#570, #571). Remotes now live in one TOML file, `remotes.conf`, as
  `[remote.NAME]` records typed `ssh`, `putty`, `wsl`, `docker` or `cmd`. A record can override `program`, `base`,
  `args` and `args_after`, and `[defaults.TYPE]` sets them for every record of a type. `on` puts a container on
  another record's host, and a `Work = remote:NAME` launch profile opens a plain terminal there. At the first launch,
  agterm-win converts `remote.properties` and a macOS `remotes.conf` once, keeps both originals and says so in the
  notice bar.
- **Tunnels and containers per remote** (#570, #571). A record's `forward` keeps its tunnels open in one `ssh -N` or
  `plink -N` while its window is open, and `window list` reports them under `remote.forward`. `create.*` creates or
  starts a docker record's container. File ▸ Recreate Container… and `agtermctl server recreate` build it afresh.
- **Recipes for bash and PowerShell** (#575, #576). The cookbook recipes and the agent skill gain bash (Git Bash, WSL)
  and Windows PowerShell 5.1 versions beside the zsh ones. The resume recipes pin a pane's restore line on Windows.
  The agent-hook installer adds shell integration to `~/.bashrc` and the PowerShell profiles, so agents with no hooks
  of their own show their status in Git Bash and PowerShell panes too.

## From agterm 0.46.0

- **iPhone app** (#528). agterm's iPhone app, in testing, now works with agterm-win and with agterm-server on
  Windows, Linux and WSL: it lists the host's sessions with their agent status, opens one pane at a time to read and
  type in, and answers Claude Code's questions as cards. Pair from Settings ▸ Phones ▸ Add Phone… in agterm-win,
  which shows the code and its QR, or with `agtermctl phone pair` on an agterm-server host; `phone list` and
  `phone remove` manage paired phones. The phone connects over ssh, so the PC needs OpenSSH Server, and Settings ▸
  Phones warns when it is off. A question waits for the phone while its pane is out of view, and a key in the pane
  takes it back. Rerun Help ▸ Install Agent Status Hooks, or `agterm-server install-hooks`, to send Claude's
  questions to the phone. Push alerts come through agterm's relay. The app itself is upstream's; see the iPhone
  guide on agterm.com.

## Fixes

- **Remote rows in the ☰ menu and the palette** (#568, #569). New Remote Session, Open Remote Window, Attach Remote
  and Reset Live Sessions were always greyed out there. They now work as they do in the File menu.
- **A server window's sidebar** (#561, #562). A server window lists the server's sessions and workspaces at its top
  level, with no group row named after the server. New Top-Level Session and a right-click on the empty sidebar act
  on the server.
- **Title-bar right click** (#560, #563). A right click on the title bar opens the window's menu. A failed window
  tint now shows a notice.
- **agtermctl stream commands** (#511). `zmx present`, `catalog subscribe` and `overlay page serve` no longer crash
  when their stream ends.

## Infrastructure

- CI keeps a crash dump of agterm-server-win or agtermctl (#511).
- New CI workflow `cookbook-windows.yml` checks the bash and PowerShell recipes (#575).
- The macOS app builds on windows-port again (#573, #574).
- The roadmap adds the iPhone app, a return to unforked agterm-server, and localization (#551).

## Store

What's new since 0.46.1

New
- Use agterm's iPhone app, in testing, with agterm-win and agterm-server: see sessions, read and type, answer
  Claude Code's questions.
- One remotes.conf file for all remote hosts, read from your old settings automatically.
- Remotes can keep ssh tunnels open and create their docker container.
- Cookbook recipes and agent status for Git Bash and PowerShell.

Fixes
- Remote items in the ☰ menu and the command palette work.
- A server window's sidebar shows the server's sessions directly.
- A right click on the title bar opens the window menu.
