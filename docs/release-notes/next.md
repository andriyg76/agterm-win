## Fixes

- **The iPhone app offers Close Session on a Windows PC** (#489). agterm for Windows now tells the phone that it closes
  sessions on request, as agterm-server already did, so the official app shows Close Session for this PC's sessions;
  a server window it relays offers none, since closing there is refused.
- **Codex and agy status** (upstream #1320, #1321). A Codex answer whose question sits after a nested or `~~~` code
  block now shows as waiting for you rather than done, and an agy approval prompt shows as blocked rather than working:
  Install Agent Hooks also sets agy's status line, unless `settings.json` already has one of your own.
