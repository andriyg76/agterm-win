## Fixes

- **WSL distributions keep their names with `WSL_UTF8=1`.** With that variable set, `wsl.exe --list` writes UTF-8, and
  agterm read it as UTF-16: the profiles and `remotes.conf` got garbled names. Now agterm reads either, and a
  `remotes.conf` it wrote with such names and nobody changed since is rewritten with the right ones.
