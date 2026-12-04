## New features

- **Dialog style** (#312). Settings ▸ Interface ▸ Dialog style picks how agterm's own confirmations, choices, rename
  prompts, notices and About appear: Classic, the card as before, or Terminal, drawn over the window in the terminal's
  theme and font. `agtermctl dialog style classic|terminal|toggle` sets it from a script.
- **Launch banner** (#322). A small banner shows from the moment agterm starts and names what it is waiting on, and the
  windows now open and paint before saved sessions are restored instead of appearing frozen. `agterm-win.log` records
  how long each launch step took. The control socket now comes up after the sessions start, so `agtermctl` waits a
  little longer at launch.
- **Page strip** (#317). A page shown over a session has the strip macOS draws: the page's name and title, Hide (when
  the title bar shows the overlays button) and Close. A chromeless page has none.
- **Pages talk back** (#314). A page opened from a file can send requests to agterm (`--js` and `data-agterm`
  controls), and a page a server opened sends them to that server. The annotate-document recipe's submit now works on
  Windows, with its chord labelled Ctrl+↵.
- **Pages on server sessions** (#323). `agtermctl session overlay open` with `--html`, `--url`, `--image`,
  `--markdown-file` or `--text-file` works on a server session too, showing the page from this machine's files; `tree`
  lists it under the session's pages.

## Fixes

- **Smoother sidebar** (#319). Status, name and attention changes redraw only the sessions that changed instead of
  rebuilding the whole sidebar, so it no longer flickers or lags under a busy server, and a click or drag is no longer
  lost to a redraw.
- **Title bar layout** (#326). The sidebar button sits at the sidebar's edge and the File…Help menu starts over the
  terminal; with the sidebar hidden both move up to the app icon.
- **Current agterm-server** (e085f64). Installing agterm-server into a WSL distribution now installs the server of
  the 0.45.4 release.

## Infrastructure

- The sidebar-resize test no longer fails now and then on hosted CI (3be83b3).

## Store

- Dialog style setting: app dialogs as classic cards or drawn over the terminal.
- Launch banner, and windows that paint before saved sessions come back.
- Page overlays get a title strip with Hide and Close, can talk back to agterm, and open on WSL server sessions.
- Smoother sidebar, and the sidebar button and menu now line up with the sidebar.
