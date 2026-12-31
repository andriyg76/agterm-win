Update agterm-server along with agterm: the idle CPU fix on Windows and the launch profiles on Linux are in the server.

## New

- **Agents in a local WSL session can report to agterm** (#890). Settings ▸ System ▸ Agents in local WSL sessions ▸
  Report their status to this agterm gives a local WSL session its `AGTERM_*` and agterm's own `agtermctl.exe`, so
  an agent's status, HUDs and questions land on that session instead of an agterm-server in the distribution. Each
  hook then runs `agtermctl.exe` through WSL, about 0.15 to 0.3 s that the agent waits on every tool call, so the
  switch is off, and an update leaves it off; off, a WSL session is as in 0.50.1.
- **A Linux agterm-server offers launch profiles, as a Windows one does.** New Session lists the server's bash, zsh and
  fish, the account's shell first as the default; pick another default per server. A Zsh session under a bash account
  keeps shell integration, splits, duplicates and restores as zsh. Edit Profiles… opens the server's
  `profiles.properties` in your editor (`$VISUAL`, `$EDITOR`, else nano, vim or vi) to add or hide a profile; the file
  exists only once you edit it. Update the server to see them.
- **agterm-server for Windows has an installer** (#610). `agterm-server-win-VERSION-x64-setup.exe` (and arm64) installs
  it **just for you**, in your profile with no administrator, or **for all users** in Program Files, where every other
  user turns it on from the Start menu. It asks whether it starts when you sign in, which starts off when agterm for
  Windows is installed for you (only one of the two can serve your sessions), and whether its icon shows. For all users
  it can also install the OpenSSH Server and make agterm the shell of every ssh login, which phones need; uninstalling
  puts the previous shell back. Updates keep your choices, and uninstalling keeps your sessions, state and paired
  phones. `scoop install agterm/agterm-server-win` installs it too, and `agterm-server autostart --on|--off` turns the
  sign-in start on or off. [Install agterm-server on a Windows PC](https://agterm-win.gushuley.com/docs#server-windows-install).
- **A program agterm cannot take says why** (#928). With agterm as Windows' default terminal and agterm-server serving
  this PC's sessions, a console program opens in Windows' own console, as agterm cannot start beside the server; a
  notification now says so once, and its button opens Windows' own default terminal setting.

## Fixes

- **An idle agterm-server no longer spends a quarter to half of a CPU core.** On Windows the Swift runtime checks its
  worker threads once a second with a Windows call that walks every thread on the machine. The server's own
  once-a-second wake-up landed on that check every time, so it ran in full: an idle server with nobody connected used
  25–52% of a core. The server now waits on a thread of its own and wakes only when a listing is due, or when a
  request comes. A server with a window attached gains too: on a test machine from 88% of a core to 18%.
- **WSL distributions keep their names with `WSL_UTF8=1`.** With that variable set, `wsl.exe --list` writes UTF-8, and
  agterm read it as UTF-16: the profiles and `remotes.conf` got garbled names. Now agterm reads either, and a
  `remotes.conf` it wrote with such names and nobody changed since is rewritten with the right ones.
- **A narrow window's title bar no longer draws two buttons on top of each other.** At about 560 px the sidebar toggle,
  which ends the sidebar's column, landed on the split and overlay buttons. Now it moves left to make room, and when the
  bar is still too narrow the leftmost action buttons give way, as the menus already fold behind "…".
- **agtermctl says why it could not reach agterm.** On Windows every failed connection read "agterm may be stopped";
  now it names the Windows error, and an access refusal, which a sandboxed agent's command gets, says so and asks to
  run the command outside the sandbox.
- **The ssh password question marks a wrong answer in red, and a cancelled login in amber.** "That passphrase did not
  work" is a red line under the question, in both dialog styles, instead of plain text among the rest; the strip of a
  window whose login you cancelled or whose host key you refused is amber, not an error's red.
- **agterm removes its control socket file when it quits.** A file left by an earlier run stayed in
  `%USERPROFILE%\.local\state\agterm-win` until the next start. A file another install of agterm has bound since is
  left alone.
- **Find on a markdown page marks the word, not the space above it.** On a heading, a paragraph's first line or a list
  item the mark reached up over the gap before it.

## Store

What's new since 0.50.1. Update agterm-server on your hosts too: its fixes and launch profiles are in it.

New
- Coding agents in a local WSL session can report their status to agterm. The switch is in Settings, System, and is off by default: it slows each agent tool call by a fraction of a second.
- A Linux agterm-server offers launch profiles: its bash, zsh and fish, and your own.
- agterm-server for Windows has an installer of its own, for one user or for all.

Fixes
- An idle agterm-server on Windows no longer uses a quarter to half of a CPU core.
- WSL distributions keep their names when WSL_UTF8 is set.
- A narrow window's title bar no longer draws two buttons on top of each other.
- A wrong ssh password is marked in red, and a cancelled login in amber.
- agtermctl says why it could not reach agterm.
- Find on a markdown page marks the word, not the space above it.
