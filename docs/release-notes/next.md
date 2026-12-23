## Fixes

- **The iPhone app offers Close Session on a Windows PC** (#489). agterm for Windows now tells the phone that it closes
  sessions on request, as agterm-server already did, so the official app shows Close Session for this PC's sessions;
  a server window it relays offers none, since closing there is refused.
- **Codex and agy status** (upstream #1320, #1321). A Codex answer whose question sits after a nested or `~~~` code
  block now shows as waiting for you rather than done, and an agy approval prompt shows as blocked rather than working:
  Install Agent Hooks also sets agy's status line, unless `settings.json` already has one of your own.
- **A long line stays whole when a session is shown again** (#883). Attaching to a running session, by reopening agterm
  with Live sessions or from a server window or a phone, replayed a line wider than the pane as one line per screen row,
  so the terminal could not reflow it and a long URL was cut at the wrap. zmx-win 1.0.1.7 (agterm's zmx patches 0014 and
  0015, upstream #1334) sends it whole to a client of the same width; a client of another width still gets one line per
  row. Sessions already running keep the old replay until they restart.
