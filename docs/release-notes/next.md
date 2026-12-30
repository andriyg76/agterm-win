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
- **An idle agterm-server no longer spends a quarter to half of a CPU core.** On Windows the Swift runtime checks its
  worker threads once a second with a Windows call that walks every thread on the machine. The server's own
  once-a-second wake-up landed on that check every time, so it ran in full: an idle server with nobody connected used
  25–52% of a core. The server now waits on a thread of its own and wakes only when a listing is due, or when a
  request comes. A server with a window attached gains too: on a test machine from 88% of a core to 18%.
- **agterm removes its control socket file when it quits.** A file left by an earlier run stayed in
  `%USERPROFILE%\.local\state\agterm-win` until the next start. A file another install of agterm has bound since is
  left alone.
