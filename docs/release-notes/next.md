## New features

<!-- pending -->
- **`agterm-server update`** (#609). An agterm-server installed with the one-line installer or `agterm-server install`
  updates itself, on Windows and Linux: `agterm-server update --check` says whether a newer release is out, and
  `agterm-server update` downloads it, checks its checksum and installs it over the running server, whose sessions
  stay. A copy installed by winget, Chocolatey or Scoop, or from the release's installer, says which command updates it
  instead.
- **Pair Phone says what it pairs with** (#848). Window ▸ Pair Phone with This PC… (in a server window, Pair Phone
  with agterm-server on HOST…) and Settings ▸ Phones ▸ Add Phone first explain that the phone pairs with the host, not
  the window, and gets every session and window that host shows to other hosts; Continue goes on to the pairing code,
  Cancel stops.
- **Hosts say which platform they run on** (#755). agterm for Windows and agterm-server answer `agtermctl version` with
  `kind`, `windows`, `linux` or `macos`, and the plain output prints it as `platform:`, so a phone or another host can
  name a host as Windows, Linux or Mac rather than by how it serves.
- **Server windows reuse their shells** (#895). A WSL or docker server window runs its short commands (`session new`,
  `session close`, `version` after the connect and the like) on a few shells it keeps open on that host, rather than
  starting `wsl.exe` or `docker exec` for each one: connecting a WSL server and opening and closing six sessions started
  `wsl.exe` 19 times instead of 37. A shell left idle closes after a minute; the connect's own handshake still runs on
  its own, so Stop and Retry end it as before.

## Fixes

- **agtermctl and agent hooks answer faster** (#891). agterm for Windows opened its log again for every line, on the thread
  that draws the window, and an antivirus scan held each opening for about a frame: a control request took ~20 ms where it
  now takes ~2.
