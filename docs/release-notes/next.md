Update agterm-server along with agterm: reviews in a server session, saving a file from one and `open` rules on a
server's file need agterm-server 0.50 on that host too.

## New

- **Reviews** (upstream 0.50). An agent or a script shows you a document, a diff or a rendered HTML page with
  `agtermctl review open` (`--diff`, `--render`): you write notes on its lines, answer the questions it pinned to them
  and press Submit, and `--wait` prints your notes and answers back to it. Until then the session reads blocked. It
  works in a session on this PC and in a session of an agterm-server, as on a Mac: Contents, Inbox, Notes, File note,
  Later, Submit and Cancel sit in the window's strip, the rest behind "…" when it is narrow. Ctrl+Enter submits and
  saves a note, Ctrl+W and Esc step back. Notes are saved as you type, and closing a window or quitting saves what you
  wrote first. A rendered page runs no script and reaches no network. A review an agterm-server opens shows on the
  screen that leads its pane (this PC, a Mac or the iPhone) and outlives a dropped connection; `review open` run on this
  PC for a server session shows a file of this PC over it and stays on this PC, as on a Mac. `--pane` is refused on Windows,
  which shows a review over the whole session, also one a server opened in one pane. A new guide page,
  agterm-win.gushuley.com/reviews, shows how an agent opens one.

- **ssh asks in the server window for a passphrase or password** (#588). A server window's commands and panes used to
  ask nothing and fail when a key had a passphrase or the host wanted a password. Now the question opens in that window,
  in ssh's own words, as a terminal panel or the classic card, as your dialog style says: an unknown host key, a key
  passphrase or a password. One question serves every connection waiting on it. A passphrase or password is kept in
  memory, encrypted, for that window only until it closes, and is never saved; a host key is never answered from
  memory, and a server's own one-time code is asked every time. Cancel or Don't Connect ends that login, the window's
  strip says why, and nothing asks again until Retry. A host open in two windows keeps its question while either is
  open, a question in a window you close moves to the other one, and a Cancel holds the logins of both.

- **Onboarding sets up the look and the places you work** (#531). A new profile first picks its look: light or dark
  mode, theme, text size, sidebar density and the dialog style, with the window behind showing each change. Then it
  lists where sessions can run (WSL distributions, Docker containers and the hosts of the ssh config) and installs
  agterm-server on the ones you tick. Nothing is ticked in advance, no ssh host is contacted before that, and Skip
  changes nothing. An existing profile without an agterm-server sees the places step once.
- **agterm-server on Windows has an icon in the notification area** (#948). It shows at a glance whether the server
  runs, is stopped or failed to start. Its menu starts, stops and restarts the server, pairs a phone and
  opens the log. A left click opens a small window with the state, who is connected now (a phone by its kind, address and
  time) and the paired phones. Stop asks first when someone is connected and says who loses the connection; the
  sessions keep running. Quitting the icon leaves the server running. Its switch, like `agterm-server autostart
  --on|--off`, turns the server's start at sign-in on or off. `agterm-server install` starts the icon, `--no-icon`
  leaves it out, and `agterm-server uninstall` now removes the server for this user, keeping its state and
  the phones.

- **Text, log and markdown pages open at once, without a browser** (#862). A source file, a config or a log (`--text`,
  a clicked file, a page another host serves) draws natively: a 4 MB log shows its first screen in about 150 ms instead
  of several seconds, and code is colored as you look at it. The bar, keys, Find, Wrap, Follow and Columns stay as they
  were. A markdown file draws natively too, with its headings list, links, tables, pictures and code; an animated GIF
  shows its first frame, a long line in a code block wraps, and a table too wide for the page wraps its cells instead of
  scrolling on its own. While a screen reader runs, a markdown file opens in the browser page as before, which a screen
  reader can move through by heading. A patch still opens as before.

- **Pages show their title first, and Markdown headings are smaller** (upstream 0.50). The strip over a page shows the
  page's own title and its file or address dimmed after it; a long title is cut before the address, and a titled page on
  this PC or the local network shows only its title. A dashboard card covered by a page shows the title, then the
  address under it. A Markdown page draws its headings smaller, with no line under the first two levels, as on the Mac.

- **Splits and remote panes behave as on the Mac** (upstream 0.50). Ctrl+D or `session split` in an agterm-server
  session moves the keyboard to the new pane once the server shows it, unless a rename or Find took it meanwhile; a bare
  `session split` on a session of another host no longer hides a split the host opened meanwhile. `session split close
  --pane-id` closes either pane, and the other takes its place, which a dashboard card follows. While a server's or
  another host's pane waits for its host or has stopped there, `session type`, `session paste`, Ctrl+V and a file drop
  are refused with the reason instead of going nowhere.

- **`agtermctl act` and `call` run an action or a control command by name** (upstream 0.50). `agtermctl act toggle_split`
  runs a keymap action in the frontmost window, with the menu's availability checks; `agtermctl call session.split
  --args '{"mode":"on"}'` sends any control command with JSON arguments and prints the JSON reply. `--list` on either
  shows the names. Give Windows paths in `call`'s arguments as `/C:/…`, since agtermctl does not know which strings in
  free JSON are paths. `tree` lists the sessions selected in the sidebar as `sidebarSelection`, and `workspace new
  --after` / `--before` place the new workspace next to another one.

- **Save a file from a server session** (upstream 0.50). Ctrl+Alt+click on a path in a server window's pane copies the
  file, up to 64 MB, and asks where to save it on this PC, naming the host and the path; Windows may ask before opening
  it, as for a download. When it cannot be saved, a panel over the session says why. The server needs this version too.

- **`open` rules take any file, also from a server** (upstream 0.50). A keymap `open` line now runs on a file agterm has
  no page for, such as `open *.xlsx start "" "%AGT_PATH%"`, where a Ctrl+click used to reveal it. In a server window the
  rule runs on a copy of the server's file here; a copy of a type with no page is limited to 64 MB.

## Fixes

- **A refused host key or a cancelled login no longer leaves ssh running.** ssh.exe and its console stayed after such a
  failure; now they end within seconds, and a login ssh refuses is told in ssh's own words instead of "WSL distribution
  is not reachable".
- **One agterm-server opens one window, also under two names.** A second name for an open server (an alias, an address)
  opened a second window, and the first lost its connection without notice; now the open window comes forward, as on a
  Mac.
- **A window file that could not be read at launch is never written over.** Quitting used to replace it with an empty
  window. Now a broken one is set aside as `<id>.unreadable-<time>.json` and the window starts empty, with a notice and
  Show File; a busy one, or one a newer agterm wrote, stays where it is, and nothing is saved over it in that run.
- **An agent in a sandbox asks to run agterm's commands outside it.** The agterm skill now tells an agent whose sandbox
  refuses agterm's socket (Codex) to ask you to run that one command outside the sandbox, instead of saying agterm is
  stopped.
- **Updating agterm no longer turns ssh:// links or the default terminal back on.** The installer ticked again what
  an earlier install chose, so an update, a silent one through winget too, made agterm the ssh:// handler or Windows'
  default terminal again after you had turned it off in Settings. Now both start ticked only while agterm holds them,
  and unticking them at an update changes nothing: Settings turns them off.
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
- **agterm-server no longer stops answering while a session closes on a busy disk.** Closing a session or a
  workspace, or a shell's own exit, could hold every other request, the iPhone and the session list for up to two
  seconds while the server waited for its state files to reach the disk; it now writes them in the background, and a
  command still answers only once its change is on disk.
- **With agterm as Windows' default terminal, this PC's sessions stay with agterm-server** (#950). At sign-in agterm
  could open by itself in a window titled "agterm-server.exe" and take this PC's sessions, while the server closed; a
  phone or a Mac then lost them whenever agterm was quit. The server now starts with no console for Windows to hand
  over, and agterm turns down the server's console if it is ever handed one. Update agterm-server (or install it again)
  to fix an existing install: its sign-in task is registered again with the new start.
- **A page that could not load says so, with a Reload.** A failed page showed an empty area. It now shows "The page
  could not be loaded", the reason and a Reload button that the keyboard (Tab, then Enter or Space) and a screen reader
  reach. A page whose browser never started stayed empty and "loading" for good; after 30 seconds it now fails with
  "The browser did not start", Reload starts the browser again, and a browser that answers late still shows the page.
- **agterm started again after it was killed leads its server panes again** (#851). After agterm was ended from Task
  Manager or by a crash, a docker container's server window came back with its panes as followers: typing went nowhere
  until each pane was taken back by hand, since the killed agterm's attach was still running in the container. Each pane
  now takes its lead back when the window opens again, over docker and over ssh. A pane that another computer or phone
  took over in the meantime stays with it.
- **A server window keeps its focused workspaces and its filter** (#336). Opened again, a server window showed every
  workspace. It now comes back with the workspaces it was focused on and the filter it had.
- **The panel shown while files are pasted to another host stays up until the copy ends.** It closed after 30 seconds
  though the copy went on; it now waits up to 10 minutes (upstream 0.50).
- **Close Split in a session of another computer ends the pane shown on the right or at the bottom** (upstream 0.50).
  After Swap Panes it could end the other program; an agterm-server or Mac with an older agterm now refuses it instead.
- **Restarting a pane of a server reached over ssh no longer reports a failure.** The restarted pane stayed blank for
  about 10 seconds, then came back, and the restart said its new shell "could not be verified in time": the pane waited
  for the restart's own ssh login to finish, while the server waited for the pane. The pane now attaches at once.

## Infrastructure

- **Every build carries its own agterm-server** (#903). A build between releases installs the agterm-server built from
  its own commit, versioned `<line>.0-agw.g<commit>`, instead of the last release's; no intermediate server releases are
  published any more.

## Store

What's new since 0.49.3. Update agterm-server on your hosts too: several of these need its 0.50.

New
- Reviews: an agent shows you a plan, a document or a diff; you write notes on its lines, answer its questions and press Submit, and it reads your answer.
- When ssh asks for a password or passphrase, agterm shows the question in the window and remembers the answer while the window is open.
- Onboarding sets up the look and lists the places sessions can run: WSL, Docker and your ssh hosts.
- agterm-server on Windows has an icon in the notification area: its state, who is connected, start and stop.
- Text, log and markdown pages open at once, without a browser.
- Ctrl+Alt+click saves a file from a server session to this PC.
- Open rules in the keymap take any file, also a server's.
- agtermctl act and call run an action or a control command by name.
- A page shows its title first, then its file or address.

Fixes
- Restarting a pane of a server over ssh no longer reports a failure.
- Updating agterm no longer turns ssh:// links or the default terminal back on.
- A session that ends on agterm-server ends at once on the iPhone.
- Pairing an iPhone no longer fails now and then.
- A page that could not load says so, with a Reload.
- agterm started again after it was killed leads its server panes again.
- A server window keeps its focused workspaces and its filter.
- A server's pane that lost its connection refuses typing and pasting with the reason, instead of losing them.
