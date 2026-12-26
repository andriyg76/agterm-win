## New

- **agterm as Windows' default terminal** (#908). With Settings ▸ System ▸ Open console programs in agterm, or the
  installer's task, a console program started outside a terminal (a `.bat`, `cmd` from Run, a tool opening a console)
  opens as a new session in agterm instead of a console window. agterm takes the console through Windows Terminal's
  OpenConsole.exe and its handoff proxy, now shipped beside agterm.exe; turning it off gives the choice back. On a PC
  where agterm-server runs on Windows itself, such programs open in an ordinary Windows console. The Microsoft Store
  copy cannot be the default terminal yet; the installer and the portable copy can.
- **ssh:// links open in agterm** (#909). An `ssh://user@host:port` link, Ctrl+clicked in a pane or clicked anywhere in
  Windows once Settings ▸ SSH ▸ Open ssh:// links in agterm (or the installer's task) is on, opens a new session running
  ssh to that host. Settings ▸ SSH, a new tab, picks where ssh runs: Windows' OpenSSH, a WSL distribution, a remote of
  `remotes.conf` or a Docker container. A PC without the OpenSSH Client is offered its install, and a link offers to
  turn on the Windows SSH agent and keep or create a key, so later logins do not ask; a PC without that agent (only
  Git's ssh, say) gets no offer, and Settings ▸ SSH ▸ Windows SSH agent stays disabled there. A new guide page,
  agterm-win.gushuley.com/ssh, covers installing OpenSSH, keys and which SSH agent to use.
- **Onboarding offers the default terminal and ssh:// links** (#908, #909). A new screen, shown once to every profile,
  new or updating, offers agterm as Windows' default terminal and as the app for ssh:// links, with nothing ticked in
  advance and the same registrations as Settings ▸ SSH and Settings ▸ System, where either is undone. Not now changes
  nothing. On Windows 10 the screen says that the default terminal needs Windows 11, and the Microsoft Store copy offers
  only ssh:// links.
- **Web pages opened by agents and scripts: separate or shared** (#862). Every `--url` and `--html` page now opens in a
  private profile of its own that keeps nothing, so no page reads another's cookies or storage. Settings ▸ System ▸ Web
  pages opened by agents and scripts (or `agtermctl browser profile shared`) instead opens them all in one browser on
  your saved sign-ins and site data, which is faster: a page then signs in as you, two pages of the same site read each
  other's cookies and local storage (an `--html` page keeps an origin, and so a local storage, of its own), and a page
  from another host's session gets the same data. The choice applies to pages opened after Save; Clear Saved Data and
  `agtermctl browser clear` empty that data and refuse while a page on it is open. Either way the pages run in one
  browser, so a crash of it shows an error on every open page until it is opened again.
- **Find and a heading list in markdown pages** (#862). A markdown page has the text viewer's bar: Find, and a list of
  its headings in place of a diff's file list. `agtermctl session overlay search` and `session overlay files --go
  N|HEADING` work on it, and the tree reports it under `htmlOverlays[].markdownView`. Server and shared pages work the
  same.
- **Ctrl+F searches the page on top** (#862). Over a text, log, diff or markdown page, Ctrl+F opens that page's own
  Find, never the terminal's find bar under it or the browser's; over any other page it does nothing.
- **One zoom for every page** (#862). Ctrl+plus, Ctrl+minus, Ctrl+0 and Ctrl+wheel in a page zoom every page, as on a
  Mac. The zoom, from 50% to 300%, is saved and read back as `htmlOverlays[].zoom`.
- **`agtermctl session overlay search --close`** (#862) clears a page's Find and gives the keys back to the text.
- **Previous and next visible session.** Navigate → Previous Visible Session and Next Visible Session, the
  `previous_visible_session` / `next_visible_session` keymap actions and `agtermctl session go --to prev-visible` /
  `--to next-visible` step through the sessions the sidebar shows, skipping the ones inside a folded workspace or under
  a folded session. They have no shortcut by default; bind one in the keymap.
- **Going to a session in a folded group shows it** (upstream 1a92e70ad, df6f272f5). Selecting a session inside a
  folded workspace or under a folded session, by a key, the palette, a notification, attention or `agtermctl session
  select`, opens its group on screen until the selection leaves, then folds it back. The saved fold does not change,
  and `agtermctl session select --no-reveal` opens nothing.
- **Set the sidebar panel's height from the command line** (upstream #1421). `agtermctl sidebar panel height N` sets the
  panel's height in points without reloading its page, and a folded panel stays folded. Dragging the panel's top edge
  and the command now keep to agterm's limits: the session list keeps at least 160 points, and a drag down stops at
  40. The height is saved with the window.
- **`agtermctl insert --submit` presses Return after the text** (upstream edb3af67e). In a page's field, once the text
  is in, Return is pressed there as the Return key does, so a chat box sends it or a form submits. Exit 3 means the text
  went in but Return was not pressed; do not insert it again.

## Fixes

- **A held shortcut repeats only a step** (upstream 0.49.1). Holding Ctrl+Shift+T opened a session for every key repeat;
  now a held key repeats only the steps that make sense held, such as next and previous session, workspace or window,
  Back and Forward, and the font size. Any other shortcut, a custom command and a leader sequence run once per press.
- **Reopen Closed Item works with Settings or a page in front** (upstream 0.49.1). Ctrl+Shift+Z reopens the last
  closed session or workspace while Settings or a page has the keyboard. In a text field with something to undo, and
  in a page's field, the keys stay the field's.
- **A markdown page on agterm-server for Windows shows its pictures and links under a short path.** A page opened
  through an 8.3 path such as `C:\Users\ANDRIJ~1\…`, which some tools and older scripts pass, was refused, and so were
  its pictures and links, because the server compared the short spelling with the long one as text. Both are now
  resolved before they are compared; a path that leads outside the page's folder, through a junction too, is still
  refused.
- **A markdown page no longer serves a file through a link with a NUL in it.** On Windows a link such as
  `.env%00.md` inside a markdown page's folder passed as a markdown file and opened the file before the NUL; such a link
  is now refused.
- **The agent hooks settings file is written on the first try.** Writing `agent_hooks.conf` right after it had been
  replaced could fail on Windows while the old file was still held open, and agterm then went without its starter
  until the next launch. It now retries, as agterm's other settings writes do.
- **A reopened session runs its restore pin** (upstream #1403 and its follow-ups). A session pinned with
  `agtermctl session restore "<command>"` that you close and reopen, from Reopen Closed Item, the Recent list or
  `agtermctl recent open`, starts its pinned command again and keeps the pin, as it does at launch; a closed window
  reopened while agterm runs does the same for each of its sessions. A session with no pin comes back at a plain prompt
  instead of replaying what it was running.
- **A restore pin set before a pane's shell starts replaces what it was about to run.** Pinning a restored pane that
  has not started yet, such as a hidden split, cancels the command it was going to replay, and `session restore --none`
  leaves it a plain shell; undoing a close keeps it that way.
- **Pink is agterm's own and no longer looks like red.** The pink tint is now a distinct pink (light #f050b0,
  dark #ff7ac6), so a pink session stands apart from a red one in the sidebar.
- **The Phones tab rechecks its sshd warning when Settings comes back to the front.** Fixing sshd in another window
  and returning to Settings now clears or updates the warning without reopening the tab.
- **A text, markdown or diff page shows its file's name as its title** (#862). The page strip and the tree's
  `htmlOverlays[].title` showed the temporary file agterm writes for such a page, a long name ending in `.html`.

## Store

What's new since 0.49.2

New
- ssh:// links open in agterm, through Windows' OpenSSH, WSL, a saved remote or a Docker container.
- Web pages opened by agents and scripts keep their data apart, or share your sign-ins if you choose.
- Markdown pages have Find and a heading list, and every page keeps one zoom.
- Steps to the previous or next session the sidebar shows, skipping folded groups.
- Going to a session in a folded group shows it until the selection leaves.
- Set the sidebar panel's height from agtermctl; the panel keeps room for the session list.
- agtermctl insert can press Return after the text.
Fixes
- A held shortcut no longer repeats anything but steps, such as next session or the font size.
- Reopen Closed Item works with Settings or a page in front.
- Markdown pages opened through a short Windows path show their pictures and links.
- A reopened session or window runs its pinned restore command again.
- The pink tint stands apart from red.
- The Phones tab updates its sshd warning when you come back to Settings.
