## New features

- **Keys and menus as in agterm for Linux** (#746). The menu bar is now Session, Edit, View, Navigate, Window and Help,
  with Settings and the config files under Edit ▸ Preferences and a gear in the title bar that opens Settings (Settings
  ▸ Interface hides it). Some chords change: Ctrl+Shift+I opens Show Attention instead of pasting, Ctrl+Shift+G flags
  the session, Ctrl+Shift+M opens the dashboard, Ctrl+Shift+O opens a directory, Ctrl+Shift+J toggles the scratch pane
  and Ctrl+Alt+J the overlay, Ctrl+Shift+F finds and Ctrl+Shift+T is a second New Session; Ctrl+O and Ctrl+F now reach
  the program in the terminal.
- **New Session starts on the window's own host** (#746). In a local window Session ▸ New Session lists this PC's
  launch profiles, in a server window the server's, each ending with Default Profile and Edit Profiles…. In a server
  window Edit Profiles… opens the server's `profiles.properties` in a session there, and Ctrl+N uses the default profile
  you picked for that host.
- **Show a window to other hosts, and pass a server window on** (#763, #806). Window ▸ Show to Other Hosts, the title
  bar's menu and `agtermctl window expose` decide whether other PCs, Macs and the paired iPhone may open a window;
  hiding one disconnects whoever has it open until it is shown again. A server window this PC shows can be opened from
  another host through this PC, and its sessions show a twin cloud with "server via this PC".
- **First Session, Last Session and Developer Documentation** (#817, #835). Navigate has First Session and Last Session,
  also in the palette and the keymap, and Help has Developer Documentation…, which opens the command reference.
- **Where a link goes, before the click** (#811, #835). With Ctrl held, a pointer over a link shows its target at the
  bottom left of the pane, as on the Mac; a link to a session shows the session's name.
- **Workspace and host in the title bar, and a + on a workspace** (#814, #831). The title can show the workspace's name
  before the session's, and shows the host of a session attached from another machine; Settings ▸ Interface turns each
  on or off. With the pointer over a workspace in the sidebar, a + starts a new session in it.
- **Phones can use the terminal's theme** (#756, #786). Settings ▸ Phones ▸ Use this terminal's theme on phones, off by
  default, gives a pane opened on the phone this PC's colors and follows a theme change at once.
- **Pair a phone through a forwarded port** (#752, #782). Pair Phone and Add Phone take `host:port` as the address, so
  a phone that reaches this PC through a forwarded port gets a code that dials it; while you type an address the old
  code hides until Update QR. When the PC refuses a phone, Add Phone and `agtermctl phone pair` say why, and whether
  the code still works.
- **A warning when ssh logins do not reach agterm-sh** (#758, #801). A phone or Mac connected to a PC whose ssh server
  does not run `agterm-sh.exe` lists no sessions. Add Phone, Pair Phone, Settings ▸ Phones, `agtermctl phone pair` and
  `agterm-server install` now say so, and Settings ▸ Phones ▸ Copy sshd Fix copies the command that fixes it.
- **ssh keys that reach only agterm** (#753, #820). `agtermctl remote key add|list|remove` adds an ssh key that runs
  `agterm-sh.exe` whatever the PC's default ssh shell is, so another agterm-win can use this PC as a remote with that
  key alone. Such a key serves agterm-win clients, not a phone or a Mac.
- **Agent status hooks and skill offered at first start** (#559, #787). A first start, or the first one after this
  upgrade, offers to install the agent status hooks, the agterm skill, both or neither, and lists what changes first;
  Settings ▸ Agent Status still installs either later.
<!-- pending: PR not merged yet -->
- **Cursor shape and blink** (#812). Settings ▸ Appearance has Cursor shape (a bar, for example) and Cursor blink,
  as on the Mac; the cursor was always a steady block before.
<!-- pending: PR not merged yet -->
- **Mute the inactive pane** (#813). Settings ▸ Appearance ▸ Inactive pane and backdrop mute dims the pane of a split
  that does not have the keyboard, and the panes behind a floating overlay, so you see where typing goes.
<!-- pending: PR not merged yet -->
- **Notification sound and badge reset** (#815). Settings ▸ Notifications picks the sound a notification plays
  (Windows' own by default) and when a session's unseen count clears, for example only when you press Enter.
<!-- pending: PR not merged yet -->
- **More sidebar settings** (#816). Settings ▸ Interface ▸ Active window only shows the sidebar in the front window
  alone; a click on a workspace folds or unfolds it (General turns that off); Settings ▸ Appearance sets how heavy
  workspace names are and tints the sidebar.
<!-- pending: PR not merged yet -->
- **Auto-follow blocked sessions, and attention across windows** (#810). Settings ▸ Agent Status can select a blocked
  session by itself once you have been idle for a while, and Next Attention Session can step into another window to
  reach a session waiting there.
<!-- pending: PR not merged yet -->
- **Jump List** (#833). A right click on agterm's taskbar button offers New Session, New Window, Quick Terminal,
  Dashboard, Recent Sessions and Sessions Needing Attention, acting in the running agterm.

## Fixes

- **A server session's pane comes back after its link drops** (#781). When the connection to a server drops, its
  panes show "Reconnecting…" and attach again with their scrollback once the server answers, instead of stopping at
  "process exited with code 255".
- **Wrapped lines copy and open whole** (#737, #743, #777). A line the terminal wrapped copies as one line, and a
  Ctrl+click on an address or path broken across rows, inside a quote's bar too, opens it whole.
- **Markdown pages from a Windows server keep their pictures and links** (#470, #804). A page served by agterm-server
  on Windows showed its pictures as alt text and its links as plain text.
- **An HTML page opened through a short folder name loads its files** (#805, #828). A page in a folder named with a
  short `ANDRIJ~1`-style path, such as `%TEMP%` for a long user name, could not load the pictures and files beside it.
- **No console window at start on a PC without WSL** (#818, #837). agterm-win asks WSL for its distributions only when
  there are some, so a PC without WSL no longer gets a WSL update window in front of agterm.
- **agterm and agterm-server no longer crash when started from a task** (#757, #767). Started without a console, as
  from Task Scheduler or a hook, agterm, agterm-server and `agtermctl` could end at the first diagnostic they wrote;
  agterm's now go to its log.
- **agterm-server starts the new server at logon after an upgrade** (#759, #778). An upgrade that stopped early left
  the logon start on the old `agterm-server-win.exe`. Each account now has its own logon task, so one user's install
  no longer replaces another's.
- **Reinstalling the agent status hooks** (#751). Reinstalling could fail with "a file with the same name already
  exists" while Windows still held a script open; it now waits for it, or names the folder it cannot replace.
<!-- pending: PR not merged yet -->
- **The sidebar uses its full width** (#829). Sessions, status marks and a workspace's + reach the sidebar's edge
  while nothing scrolls, and the scroll bar now shows when the list is longer than the sidebar.
<!-- pending: PR not merged yet -->
- **An unreadable settings file is kept** (#832). When `native.json` cannot be read, a notice says so at start and no
  setting overwrites it; choosing Restore sessions in Settings ▸ General first saves the original as `native.json.bak`.
  Two settings saved a second apart no longer lose the second.

## Infrastructure

- **A small, fast agterm-sh** (#764, #766). `agterm-sh.exe`, the ssh shell of a Windows host, is about 2 MB instead of
  115 MB and starts in half the time. An interactive ssh login to such a PC gets a short `> ` prompt that runs `cmd`,
  `powershell` or `agtermctl` lines.
- **winget manifests on the current schema** (#745). The winget package uses the manifest schema winget-pkgs accepts.

## From agterm 0.48.0

agterm-win now follows agterm 0.48.0 (2026-12-19).

- **Snooze sessions** (agterm #1274; #771, #788, #796, #831). A session or companion can be put away for 1 hour to
  1 week from Session ▸ Snooze, its sidebar menu, the palette or `agtermctl session snooze --for 4h`, while it keeps
  running: it leaves the sidebar and its alerts are held. Navigate ▸ Go to Snoozed…, or the title bar's Snoozed
  button (Settings ▸ Interface), lists snoozed sessions of every window to open or wake them, and Settings ▸
  Notifications picks whether a snoozed session shows or wakes when it blocks. Server windows snooze theirs too.
<!-- pending: PR not merged yet -->
- **Snooze or act on several sessions at once** (agterm #1274; #830). A right click inside several marked sessions
  offers Snooze N Sessions, Close N Sessions, Flag Sessions, Mark for Attention, Tint and Move to for all of them.
- **An HTML panel in the sidebar** (agterm #1261; #770, #788). `agtermctl sidebar panel open --html FILE` docks a page
  at the bottom of a window's sidebar, with fold, Reload and Close, and it comes back with the window.
<!-- pending: PR not merged yet -->
- **The sidebar panel in server windows, and taller by dragging** (agterm #1261; #795). Server windows show the panel
  too, and a drag on its top edge sets its height, kept with the window.
- **A paused login after an SSH agent says no** (agterm #1257; #769, #788). When an agent such as a confirming one
  refuses a login, a server window stops retrying and asking again: it shows a notice with Retry and Open Log, and
  `agtermctl window remote reconnect` or `session reconnect` resumes it.
<!-- pending: PR not merged yet -->
- **Retry Connection in a server session's menu** (agterm #1257; #794). A server session waiting for its link has
  Retry Connection in its menu, and its pane waits too while the window's logins are paused.
<!-- pending: PR not merged yet -->
- **A completed status comes back** (agterm #1264, #1290; #800). A completion nobody cleared is still shown after a
  window reopens, agterm-win relaunches in Live sessions mode or agterm-server restarts, while the pane's shell ran on.
- **The phone runs custom commands and keeps the PC's size** (agterm #1272, #1278; #773, #774, #788). A custom command
  picked on the iPhone runs in the pane the phone shows, and Keep current size shows a pane at this PC's size.
- **Live restore and Undo Close** (agterm #1254, #1262; #775, #788). In Live sessions mode a pane's restore command runs
  when its shell was gone at launch, and Undo Close reopens a session closed in a server window.
- **Read a page, find by hidden text, select quietly** (agterm #1285, #1287, #1279; #797, #799, #772, #807, #788).
  `agtermctl session overlay page` prints the HTML or, with `--text`, the text of the page an overlay shows; `pick`
  items take a `search` string that matches but never shows; `session select --no-reveal` selects a session without
  scrolling the sidebar to it.
- **agterm-server no longer leaks memory on every `tree`** (agterm #1294). A Linux agterm-server, in WSL or over ssh,
  kept about 1 MB per call, so a client polling it could exhaust the host's memory.
- **Smaller fixes** (agterm #1265, #1281). A new session taking the selection no longer leaves the previous one's
  completion shown, and an Android client is treated as a phone.

## Store

What's new since 0.47.2

New
- Keys and menus follow agterm for Linux, with a Settings gear in the title bar.
- New Session lists the profiles of the window's own host, a server's included.
- Snooze a session for an hour up to a week, and find it again in Go to Snoozed.
- Show a window to other computers, or keep it to yourself.
- A link shows where it goes while Ctrl is held.
- First Session and Last Session in the Navigate menu.
- The title bar can show the workspace and the remote host.
- Phones can use the terminal's colors.
- Pair a phone through a forwarded port, and see why a pairing was refused.
- A docked web page at the bottom of the sidebar for scripts.
- Agent status hooks and skill offered at first start.
<!-- pending: PR not merged yet -->
- Cursor shape and blink settings.
<!-- pending: PR not merged yet -->
- The unfocused pane can be dimmed.
<!-- pending: PR not merged yet -->
- Pick a notification sound and when the unseen count clears.
<!-- pending: PR not merged yet -->
- More sidebar settings: front window only, click to fold, name weight, tint.
<!-- pending: PR not merged yet -->
- Follow blocked sessions by itself, and step to attention in other windows.
<!-- pending: PR not merged yet -->
- Taskbar Jump List with New Session, Dashboard and more.
<!-- pending: PR not merged yet -->
- Snooze, flag, move or close several marked sessions at once.

Fixes
- A server session reconnects by itself after its connection drops.
- Wrapped lines copy as one line, and wrapped links open whole.
- Markdown pages from a Windows server show their pictures.
- No WSL window at start on a PC without WSL.
- No crash when started from Task Scheduler.
- The server's logon start points at the new version after an upgrade.
- A declined SSH agent prompt no longer comes back every few minutes.
<!-- pending: PR not merged yet -->
- The sidebar uses its full width when nothing scrolls.
<!-- pending: PR not merged yet -->
- An unreadable settings file is kept and backed up instead of overwritten.
