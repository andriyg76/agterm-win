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

## Fixes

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

## Store

What's new since 0.50.1

New
- A Linux agterm-server offers launch profiles: its bash, zsh and fish, and your own.
