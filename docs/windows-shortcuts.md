# Windows shortcut assignments

Agreed 2026-11-25 against agterm's macOS defaults. This is the target scheme and the implementation status of
this change, not a claim that every macOS feature already exists in agterm-win.

Use Command → Ctrl where the combination is free, with the shell exceptions and explicit assignments below.
In `keymap.conf`, `cmd` still means the Windows key; it does not mean Ctrl. No default uses the Windows key.

## Available actions

These defaults are applied by this change. Existing menu/control actions stay available when their shortcut is removed.

| Action | macOS default | Windows default | Behavior / scope |
|---|---|---|---|
| New Session | Command+N | Ctrl+N; Ctrl+Shift+T | In the selected session's workspace: Local, or that session's server workspace. With no selected session, use the local default profile. A server's session starts the default profile picked for that remote on this PC, else the server's. |
| Close Session | Command+W | Ctrl+W; Ctrl+F4 | Dismiss a visible overlay first; otherwise close the session. Ctrl+F4 is available when it is free in the keymap. |
| Previous / next session | Command+Option+Up / Down | Ctrl+Alt+Left / Right | Sidebar order, wrapping; distinct from the recent-session switcher. |
| Back / forward | Command+[ / Command+] | Ctrl+Shift+[ / Ctrl+Shift+] | The sessions this window showed, as a browser's history (`session_back` / `session_forward`). Ctrl+[ is Esc in a terminal, and Alt+Left/Right stay the shell's. |
| Find | Command+F | Ctrl+Shift+F | Search terminal output; agterm-linux's chord, so Ctrl+F stays the shell's. |
| Increase font size | Command++ | Ctrl++ | The plus key is Ctrl+Shift+= (`ctrl+shift+=` in keymap.conf); Ctrl+= is not an alias. |
| Decrease / reset font size | Command+- / Command+0 | Ctrl+- / Ctrl+0 | Focused terminal. |
| Split side by side | Command+D | Ctrl+Shift+D | Show/hide a side-by-side split; Ctrl+D remains available to the shell. |
| Split top and bottom | Command+Shift+D | None | Menu/control action. |
| Focus primary / second pane | Command+Option+Left / Right; Ctrl+1 / 2 | Ctrl+1 / Ctrl+2 | Primary = left/top; second = right/bottom. |
| Scratch | Command+J | Ctrl+Shift+J | Show/hide the session's scratch terminal; agterm-linux's chord. |
| Overlay | Command+Shift+J | Ctrl+Alt+J | Show/hide an existing local or server session overlay. Does not create an overlay when none exists. Page content with keyboard focus may own its keys. |
| Close a viewer page | Esc; Command+. | Esc; Ctrl+. | On a picture, markdown, text, log, diff or JSONL page, one layer per press: an open diff file list, then the search, then the page. Web pages keep Esc for their own forms, and a page companion stays open. Ctrl+. stands for Command+., since Windows has no Command key and Ctrl+. is free in a page; held keys do not repeat. A page that failed to load leaves every app shortcut to the window and closes on a bare Esc or Ctrl+.; its document gets no keys. |
| Esc on a web page (`--esc`) | Esc; Command+. | Esc; Ctrl+. | Only a `--url` page opened with `--esc close` or `--esc hide`: a press the page's own scripts leave unhandled closes or hides it. Without `--esc` a web page keeps Esc. An open palette keeps the key. |
| Reload Page | Command+R | F5; Ctrl+R in a page | Reloads the page in front from its source, as the strip's Reload; View ▸ Reload Page. With no page in front, F5 stays the terminal's (`reload_page`). Ctrl+R works only while the page has the keyboard, since in a terminal it is the shell's history search. An open palette keeps the key. |
| Submit a review, save a note | Command+Return | Ctrl+Enter | On a review page in a session on this PC. Esc steps back as on a Mac: an open note, list or card first, then the review, asking first when it holds anything. Ctrl-click opens a link. |
| Quick Terminal | Ctrl+backtick | Ctrl+backtick | In-app toggle; a system-wide shortcut requires an explicit `global-hotkey` configuration. |
| Session Palette | Ctrl+P | Ctrl+P | Intentionally takes Ctrl+P from shell history navigation. |
| Command Palette | Ctrl+Shift+P | Ctrl+Shift+P | Search application commands. |
| Custom Commands | Ctrl+Shift+O | None | Navigate ▸ Custom Commands: run a `keymap.conf` command against the selected session. |
| Recent-session switcher | Ctrl+Tab / Ctrl+Shift+Tab | Ctrl+Tab / Ctrl+Shift+Tab | Hold Ctrl: the window's ten most recent sessions in the sidebar's current scope, the previous one highlighted; Tab walks the list, releasing Ctrl selects, Esc cancels (Windows also opens Start on Ctrl+Esc; the switch ends with the window's focus either way). Fixed, ahead of the keymap and every window, as on macOS. The title bar's recent-sessions button lists the same sessions less the current one. |
| Show Attention | Ctrl+Shift+I | Ctrl+Shift+I | Open the Attention palette for non-idle agent sessions, also from the title-bar attention indicator when Settings ▸ Notifications shows it. |
| Previous / next Attention session | Ctrl+Option+Up / Down | Ctrl+Alt+Up / Down | Navigate menu: step through blocked and completed sessions in sidebar order, wrapping, revealing the pane that set the status. Keymap actions `previous_attention_session` / `next_attention_session`; `session go --to prev-attention|next-attention`. |
| Previous / next Visible session | None | None | Navigate menu: step through the sessions the sidebar shows, in its order, wrapping, skipping those in a folded workspace or under a folded parent. No default chord: bind keymap actions `previous_visible_session` / `next_visible_session`; `session go --to prev-visible|next-visible`. |
| Clear Status | None | None | Session menu, the command palette, and the menu of a session row with a status: clears the status by hand, as `agtermctl session status idle` does. |
| Mark for Attention | None | None | An idle session row's menu: a completed status that visiting the session keeps, so attention navigation stops on it. |
| Dashboard | Command+Shift+G | Ctrl+Shift+M | Existing local-pane dashboard; agterm-linux's chord. |
| Flag Session | Command+Shift+F | Ctrl+Shift+G | Flag or unflag the selected session; agterm-linux's chord. Keymap action `toggle_flag`. |
| Copy | Command+C | Ctrl+Shift+C; Ctrl+Insert | Ctrl+C also copies while a terminal selection exists; otherwise it reaches the process. |
| Paste | Command+V | Ctrl+Shift+V; Shift+Insert | Both invoke the same paste action. |
| Select All | Command+A | Ctrl+Shift+A | Terminal selection. |
| Settings | Command+, | Ctrl+,; Ctrl+Alt+S | Both open Settings, as Edit ▸ Preferences ▸ Settings… and the title bar's gear button do. |
| Close Window / Quit | Close button / Command+Q | Alt+F4 / Ctrl+Shift+Q | The close button, Alt+F4 and Window ▸ Close Window close this window and keep it in the window library; closing the last open local window quits. Ctrl+Shift+Q and Session ▸ Quit quit. Outside Live sessions, running local sessions are confirmed first: "Close “name”?" for a window, "Quit agterm?" for the app. |
| New Window | Command+Option+N | None | Open a new named local window; local windows hold only local sessions. |
| Rename / Delete Window | None | None | Window menu and control actions; deleting the last window is refused. |
| Show to Other Hosts | None | None | Window menu, the title bar's right-click menu and the palette (Show / Do Not Show to Other Hosts), as on macOS: whether other hosts and paired iPhones are offered this window, `window expose`. A local window starts shown; a server window starts hidden and, shown, is relayed through this PC. Disabled on a relayed window (the palette names why). Keymap action `expose_window`. |
| Previous / next window | None | None | Window menu and `window go`; steps through open windows, wrapping. |
| Go to a window | Window menu | None | The Window menu lists the open windows after Previous/Next Window, server windows by their server's name, with the current one checked; the command palette offers each as `Window: <name>`. Window ▸ Open Window still lists the whole library; the palette keeps its `Open Window ›` rows for closed windows. |
| Open Directory | Command+O | Ctrl+Shift+O | Pick a folder and start a local session there, in the selected session's workspace or the clicked workspace row's; unavailable for server workspaces. agterm-linux's chord; Ctrl+O stays the shell's. |
| New Top-Level Session | None | None | Session menu and palette: start the default profile among the local top-level sessions, whichever workspace is selected. Keymap action `new_root_session`. |
| New Session on Server | None | None | Explicit server menu/control action, separate from Ctrl+N's active-context behavior. |
| Attach Remote… | Command+Shift+R | Ctrl+Shift+R | Session ▸ Remote and palette, as on macOS: pick a `remotes.conf` remote (the only one is taken without asking), then one of its sessions, shown with its place, folder, programs and status. The session attaches at the end of the current workspace as a local row whose panes run `zmx attach` on the remote; a top-level session brings its companions. The row shows the remote session's status, HUD, notifications and asks. A panel over the selected session shows the progress and keeps a failure up for five seconds. Unavailable in a server window and with no remote. `agtermctl zmx tree HOST` and `zmx attach [--companions] HOST ID` do the same. Keymap action `attach_remote`. |
| Attach Remote Attention… | Command+Option+Shift+R | Ctrl+Alt+Shift+R | Session ▸ Remote and palette, as on macOS: Attach Remote's host pick, then only that host's sessions reporting a status (blocked, then active, then completed); a companion is shown under its parent even when the parent is idle. Keymap action `attach_remote_attention`. |
| New Remote Session… / Open Remote Window… | None | None | Session ▸ Remote / the Window menu, and the palette, as on macOS: pick a `remotes.conf` remote (the only one is taken without asking). New Remote Session starts a session in that remote's window, in the workspace named like this window's current one, through `session remote new`; it is unavailable in a server window and with no remote. Open Remote Window opens or raises the remote's window, as `window remote open` does. A remote running Live sessions (another Mac, agterm-linux) gets one window per window of it, named `host · window`: its one open window, or the one picked when it has several (`--origin-window` from the CLI); New Remote Session there creates the session in the picked host window and attaches it in this window, as agterm-linux does. Keymap actions `new_remote_session` and `open_remote_window`. |
| Recreate Container… | None | None | Session ▸ Remote and palette: after a confirmation, removes the picked docker record's container (one with `create.image` in `remotes.conf`) and creates it again, then reconnects its open window; unavailable when no record has `create`. `agtermctl server recreate NAME` does the same. |
| Restart Session | None | None | Menu action. |
| Duplicate Session / Duplicate as Companion | None | None | Session menu, session row menu and palette: a copy in the source's folder with its launch program, right after it or as its companion. Keymap actions `duplicate_session` and `duplicate_companion`. |
| Rename Session | None | None | Menu/control action; F2 reaches the terminal. |
| Clear Scrollback | Terminal backend | None | Menu action; Ctrl+Shift+K is removed. |
| Reopen Last Closed Item | Command+Shift+T | None | Reopen the newest local session or workspace in Session ▸ Open Recent. Keymap action `reopen_recent`. |
| Open link | Command+click; Command+Shift+click | Ctrl+click; Ctrl+Shift+click | A web link in a session's pane opens where Settings ▸ General ▸ Open links in says, the browser by default; with a session overlay chosen, Ctrl+Shift+click opens the browser instead. A clicked file path (`C:\…`, relative to the pane's folder, `path:line`) opens an image, markdown, text, HTML or PDF file as the session's page, and reveals any other file in Explorer; Ctrl+Shift+click reveals it. A keymap `open` rule naming the file runs instead, and a server pane's path opens the server's page. |
| Reopen Closed Item | Command+Z | Ctrl+Shift+Z | Undo a local close within its grace period, the same terminals coming back, when Settings ▸ General allows undo. Keymap action `undo_close`; Ctrl+Z stays the shell's. |

## Assigned features awaiting Windows implementation

These assignments are documented only: this change does not install placeholder handlers or claim these features work.
Do not reuse their combinations for another standard action. Until implemented, the keys can still reach a terminal
or control; a documented reservation is not a system-wide or runtime registration.

| Feature | macOS default | Windows assignment | Remaining work |
|---|---|---|---|
| New Workspace | Command+Shift+N | Ctrl+Shift+N | Workspace creation UI/action. |
| Terminal Zoom | Command+Shift+Enter | Ctrl+Shift+Enter | Focused-terminal zoom action. |
| Fullscreen | Command+Ctrl+F | F11 | True fullscreen/window restoration, not maximization; a window that quits in full screen reopens in it. Win+Shift+F is unassigned. |
| Toggle Sidebar | Command+Ctrl+S | None | Sidebar visibility action; Ctrl+Alt+S belongs to Settings. |

## Overrides and retired defaults

No persisted-data migration is needed. `native.json` and saved session data keep their formats. The shipped defaults
change for installations without an explicit override. Existing `keymap.conf` files remain in place: an explicit
binding keeps its chord when a new default would otherwise displace it. Removed defaults are not compatibility aliases;
a user can still explicitly map a supported action to an old combination.

Retired defaults include Ctrl+Shift+N/W for New Session on Server / Close Session, Ctrl+F for Find,
Ctrl+= for increasing font size, Alt+Shift+=/- for splits, Alt+Left/Right for pane focus, F2 for Rename,
Ctrl+Shift+R for Restart, and Ctrl+Shift+K for Clear Scrollback.
Ctrl+Tab no longer steps through sidebar neighbors; it is the recent-session switcher.
Show Attention moved from Ctrl+Alt+I to Ctrl+Shift+I, which no longer pastes; Dashboard moved from Ctrl+Shift+G to
Ctrl+Shift+M so Ctrl+Shift+G can flag the session, and Open Directory from Ctrl+O to Ctrl+Shift+O, leaving
Custom Commands keyless; Ctrl+Shift+T opens a new session (Reopen Last Closed Item is keyless) and Ctrl+Shift+J
toggles Scratch, Overlay moving to Ctrl+Alt+J: all matching agterm-linux.
Ctrl+Shift+Q stays Quit, unlike agterm-linux's Close Session: quitting keeps Live sessions and confirms running
ones otherwise, so a stray press loses nothing, while closing a session would end its shell.

Ctrl+D (EOF), Ctrl+J (line feed), and Ctrl+Z (suspend) are not application shortcuts. The fixed editing and Settings
aliases share the same conflict reservations as their primary shortcuts. Text fields, palettes, embedded pages,
and the sidebar have their own focus handling; terminal editing shortcuts are not global accelerators. Quit and the
Settings chords also work with the sidebar or the dashboard focused.

## Verification

`WindowsKeymapTests` covers dispatch, retired keys passing through, clipboard aliases, Ctrl+C's selection condition,
and preservation of existing explicit bindings. Menu/palette/title-bar tests check displayed shortcuts. Windows CI's
`panes-ui` case checks split and pane-focus keys; `overlay-keys` checks overlay show/hide and Ctrl+W dismissal.
The existing ARM64 `overlay-keys` skip remains documented in the integration suite; it is not a pass.
