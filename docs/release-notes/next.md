## New features

<!-- pending -->
- **`agterm-server update`** (#609). An agterm-server installed with the one-line installer or `agterm-server install`
  updates itself, on Windows and Linux: `agterm-server update --check` says whether a newer release is out, and
  `agterm-server update` downloads it, checks its checksum and installs it over the running server, whose sessions
  stay. A copy installed by winget, Chocolatey or Scoop, or from the release's installer, says which command updates it
  instead.
