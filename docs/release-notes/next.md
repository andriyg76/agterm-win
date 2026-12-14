## Changes

- **Upstream's executable names** (#630). The terminal is now `agterm.exe` and the server `agterm-server.exe`, without
  `-win`. The installer removes `agterm-win.exe` and points the Start menu entry at `agterm.exe`. **A taskbar pin to
  the old exe has to be pinned again.** `agterm-server install` registers the logon start with the new name but leaves
  `agterm-server-win.exe` alone: stop it in Task Manager before installing and delete it afterwards. Product, installer and package
  names stay `agterm-win`.
- **`agterm-ssh.exe` is now `agterm-sh.exe`** (#630). sshd's DefaultShell and `remotes.conf` records run it as
  `agterm-sh.exe -c {cmd}`. `agterm-ssh.exe` still ships as the same program, so an existing DefaultShell keeps
  working. While DefaultShell names the old program, the notice bar shows the administrator PowerShell line that
  repoints it; a later release removes the old name.
- **`remotes.conf` updated once** (#608, #630). A `cmd` record running `agterm-ssh.exe` now runs `agterm-sh.exe` from
  the same folder. A record running `cmd`, `powershell` or `pwsh` reached a Windows host through a transport that is
  gone, so it is commented out, not deleted. The original is kept as `remotes.conf.before-agterm-sh`, and the notice
  bar says what changed.

## Store

What's new

- The app's executable is now agterm.exe, the name agterm uses everywhere else.
