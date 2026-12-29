## Fixes

- **WSL distributions keep their names with `WSL_UTF8=1`.** With that variable set, `wsl.exe --list` writes UTF-8, and
  agterm read it as UTF-16: the profiles and `remotes.conf` got garbled names. Now agterm reads either, and a
  `remotes.conf` it wrote with such names and nobody changed since is rewritten with the right ones.
- **A narrow window's title bar no longer draws two buttons on top of each other.** At about 560 px the sidebar toggle,
  which ends the sidebar's column, landed on the split and overlay buttons. Now it moves left to make room, and when the
  bar is still too narrow the leftmost action buttons give way, as the menus already fold behind "…".
