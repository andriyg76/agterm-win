## New

- **Onboarding sets up the look and the places you work** (#531). A new profile first picks its look: light or dark
  mode, theme, text size, sidebar density and the dialog style, with the window behind showing each change. Then it
  lists where sessions can run (WSL distributions, Docker containers and the hosts of the ssh config) and installs
  agterm-server on the ones you tick. Nothing is ticked in advance, no ssh host is contacted before that, and Skip
  changes nothing. An existing profile without an agterm-server sees the places step once.

## Fixes

- **A session that ends on agterm-server ends at once on the iPhone.** After `exit` or Ctrl+D the phone could show
  "Reconnecting…" and an error before saying that the session ended, since the server still listed it for up to a second
  or two.
- **Pairing an iPhone no longer fails now and then on Windows.** Saving the paired phone could fail while another
  program held its file for a moment; agterm now waits that moment out.
- **`agtermctl insert --submit` presses Return only in the field that took the text.** A page that moved the keyboard
  to another of its fields between the insert and the Return got the Return there, which could send the wrong form or
  message; now such a Return is cancelled and insert answers "text inserted, Return not pressed".
- **A question that comes while the window is behind takes the keyboard when the window comes forward.** A window
  that opened while another app or the desktop kept the front left the keyboard in the terminal when a click on its
  title bar or Alt+Tab later brought it forward, so typing went to the shell instead of the question's field. A click
  into a terminal's text keeps the keyboard there, and a field you chose yourself, such as a page, the find bar or a
  rename, keeps it too.
- **Shift+Esc closes the palettes and the Attention list.** An Esc pressed while Shift was still down left them open.
- **A held shortcut steps once for every repeat, also on a busy machine.** Holding Ctrl+Alt+Right could stop a session
  short of where the held key should have taken it, about one time in ten (more on a loaded machine): when a session
  switch took longer than the key's repeat, Windows merged the repeats that came meanwhile into one, and agterm stepped
  once for all of them. It now takes all of them in one switch, so a long hold neither loses steps nor goes on stepping
  after the key is up; a session it passes over is not visited and keeps its unseen mark. A shortcut that does not
  repeat still runs once.
- **With agterm as Windows' default terminal, agterm-server keeps its sessions** (#948). The server's sign-in task gave
  it a console of its own, which Windows handed to agterm: agterm opened by itself in a window titled
  "agterm-server.exe", took this PC's sessions, and the server exited. The server now starts in Windows' console host
  with no window, and agterm turns down agterm-server's console if it is ever handed one. An update corrects an existing
  install: it registers the sign-in task again with the new start.

## Infrastructure

- **Every build carries its own agterm-server** (#903). A build between releases installs the agterm-server built from
  its own commit, versioned `<line>.0-agw.g<commit>`, instead of the last release's; no intermediate server releases are
  published any more.

## Store

What's new since 0.49.3

Fixes
- agtermctl insert --submit presses Return only in the field that took the text.
- A question that came while the window was behind takes the keyboard when the window comes forward.
- Shift+Esc closes the palettes and the Attention list.
- A held shortcut steps once for every repeat, also on a busy machine.
- With agterm as the default terminal, agterm-server keeps its sessions at sign-in.
