## From agterm 0.46.0

- **iPhone app** (#528). agterm's iPhone app, in testing, now works with agterm-win and with agterm-server on Windows,
  Linux and WSL: it lists the host's sessions with their agent status, opens one pane at a time to read and type in,
  and answers Claude Code's questions as cards. Pair from Settings ▸ Phones ▸ Add Phone… in agterm-win, which shows the
  code and its QR, or with `agtermctl phone pair` on an agterm-server host; `phone list` and `phone remove` manage
  paired phones. The phone connects over ssh, so the PC needs OpenSSH Server, and Settings ▸ Phones warns when it is
  off. A question waits for the phone while its pane is out of view, and a key in the pane takes it back. Rerun Help
  ▸ Install Agent Status Hooks, or `agterm-server install-hooks`, to send Claude's questions to the phone. Push alerts
  come through agterm's relay. The app itself is upstream's; see the iPhone guide on agterm.com.

## Infrastructure

- The roadmap names the next steps: the iPhone app, upstream's agterm-server and localization (#551).

## Store

What's new since 0.46.1

New
- Use agterm's iPhone app, in testing, with agterm-win and agterm-server: see sessions, read and type, answer Claude
  Code's questions.
