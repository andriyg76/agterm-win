## New features

- **Phone alerts wait while the PC is in use** (#595, #604). An alert for a waiting agent is held while this PC, or
  any PC or Mac attached to the session, is in use (unlocked, display on), and goes out once none is. The new
  Settings ▸ Phones ▸ Inactivity timer also counts the PC as idle after 2, 5, 10 or 30 minutes without keyboard or
  mouse input.
- **A page's links that open a new window ask first** (#600, #601). A link or script on an HTML page that would open a
  new window no longer opens WebView2's own popup. A web link the user clicked asks to open in your browser, as on a
  Mac, and a page that opens windows by itself is refused.
- **Remote windows show their probe** (#588, #589). Open Remote Window shows its check of the host in a HUD and gives
  up after 15 seconds, opening the server window with its `Checking …` notice instead of nothing. While it connects
  the notice offers Stop.
- **Server sessions come back after their daemon is lost** (#577, #585). When a host restart ends an agterm-server
  pane's daemon, Restart on that session starts it again with the command it was running instead of a plain shell.
- **Restart and lead remote panes** (#606, #607, #594). `session restart` and Restart on a row attached from
  another host now run on that host, take `--pane` or `--pane-id`, and show the new shell here. The panes of an
  agterm-server window take the lead as a local Live pane does: a pane another device leads shows the lead cover, and
  `session lead` takes it back. A restarted remote pane leads its new shell, and `tree` reports an attached pane's
  `originPaneID`. On a Linux agterm-server the panes do not yet report their lead (see Known issues).

## Fixes

- **Shortcuts over a page that failed to load** (#596, #603). A page whose file is missing, or whose browser process
  ended, no longer swallows the palette and keymap chords.
- **Characters typed through Alt key-up** (#591). zmx-win 1.0.1.5 keeps a character the keyboard layout has no key
  for (⌘, emoji) when `agtermctl session type` sends it to a Live pane.
- **Settings and session saves** (#590, #592). A save that replaces a file Windows still holds is retried instead of
  being lost.
- **annotate-document links** (#597, #602). A web link in a rendered review opens on Ctrl-click on Windows.
- **Title-bar icon** (#587). The app icon on the title bar is drawn at 32 DIP, so it fills the bar instead of half of it.

## Known issues

- **No lead on a Linux agterm-server's panes** (#649). A server window's panes and attached sessions from a Linux
  agterm-server show no lead (`tree` reads `lead: ''`), so `session lead` cannot take one. Windows ConPTY drops zmx's
  role report when the session's title follows it in the same output. Panes of a Windows agterm-server are not
  affected.

## From agterm 0.46.1 and later

agterm-win now follows agterm `master` up to 689887e1 (2026-12-12).

- **Phones.** On an agterm-server host a Claude question is not held for the phone while a Mac or PC attached to the
  session is in use, and coming back to it hands held questions back (agterm #1197). A phone can pair through an ssh
  server on a non-standard port or binary (#1204).
- **Agent hooks.** The installer leaves a `.zshrc`, `.bashrc` or `config.fish` it cannot read alone and names it,
  instead of replacing it.
- **Live mode.** A broken `settings.json` no longer ends the shells Live mode keeps (#1211).
- **Companions.** A reopened companion goes back under its parent when the parent is still open (#1214).
- **Cookbook.** annotate-document shows how many questions are unanswered, preselects checked options and fits
  phones; plannotator-tui annotates Codex replies (#1198, #1200, #1216, #1220).

## Store

What's new since 0.46.2

New
- Phone alerts wait while you use the PC, with an optional inactivity timer.
- Links that open a new window from a page ask before opening your browser.
- Opening a remote window shows its progress and stops after 15 seconds.
- Restart a remote session's pane and take the lead of a Windows server window's panes.

Fixes
- Keyboard shortcuts work over a page that failed to load.
- Saves are no longer lost when Windows briefly holds the file.
- The title-bar icon is drawn at full size.
