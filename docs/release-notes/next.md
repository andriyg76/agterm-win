## New features

- **A sidebar drawn by agterm-win** (#720, #729). The sidebar is no longer Windows' tree control but one agterm-win
  lays out and draws itself, as the Mac's. It scrolls smoothly with the wheel and the keys; typing jumps to a matching
  name; F6 moves the keyboard into the sidebar and back, Left folds and climbs, Right unfolds, Home and End jump. F2
  renames in place (Enter keeps, Esc drops), and a right click or the menu key opens the session or workspace menu.
  Ctrl+click and Shift+click mark sessions, and a drag shows where they land and scrolls when held at an edge. A name
  or info line cut short shows in full in a tooltip (#719). Only a status set with `--blink` pulses, and progress bars
  draw under their row. Screen readers and UI Automation see it as a tree.
- **The dashboard looks like agterm's** (#723, #725). It takes the whole window: the sidebar steps aside and the title bar
  shows only "Dashboard" (with the window's name, when it has one) and an exit button. Each pane is a rounded card,
  the highlighted one ringed, and its name sits in a chip on the card's bottom edge filled with the session's agent
  status color, the one the sidebar's glyph has; a blinking status pulses, an idle one takes the theme's selection
  colors. A click rings the card for a moment before entering it, and a pane its session covers with a page or a
  program shows what covers it.
- **A server window's sessions are on the dashboard** (#722). The dashboard button, Navigate ▸ Dashboard and
  `agtermctl dashboard` take the sessions of an agterm-server window, in WSL or over ssh, as they take local ones:
  each session's terminal is a card with its agent status chip, a split session gives two, and a click enters it.

## Fixes

- **Edit Remotes… on a remote window's error** (#588, #727). When a remote window's connection ends, its host
  refuses, or its WSL distribution cannot be reached, the notice bar offers Retry, Edit Remotes… and Open Log, so the
  host's `remotes.conf` record is one click away.
- **A markdown or diff page names its file** (#730, #733). The page's strip and `tree`'s `page` named a temporary
  `<GUID>.html` instead of the file the page was opened with, after a theme change in particular.
- **Sidebar fixes from the drawn sidebar** (#717, #718, #719). An info line set on a shown session makes its entry
  taller at once, the sidebar has no horizontal scroll bar, and a tip anywhere over an entry cut short shows it in full.
- **No Windows PowerShell profile on a Restricted PC** (#739, #740). agterm-win started from a shell run with
  `-ExecutionPolicy Bypass` took that for the PC's policy and added its block to the Windows PowerShell profile, so
  every later Windows PowerShell window printed "running scripts is disabled". It now reads the policy a new window
  runs with. If a window shows that error, delete the `agterm agent-status` block (or the whole file, if that is all it
  holds) from `Documents\WindowsPowerShell\Microsoft.PowerShell_profile.ps1`.

## From agterm 0.47.1 and 0.47.2

agterm-win now follows agterm 0.47.2 (2026-12-16).

- **A markdown file as a page session or page companion** (agterm #1244). `session overlay open --markdown FILE`
  takes `--page` or `--companion`, so a rendered markdown file gets a sidebar row of its own, as an HTML page does.
- **The phone is alerted once per wait** (agterm #1247). A session waiting for an answer no longer alerts the paired
  phone again every few seconds: it alerts once per wait, and not within 10 minutes of an answered alert unless it asks
  a new question.

## Store

What's new since 0.47.1

New
- A new sidebar drawn by agterm itself: smooth scrolling, type-ahead search, F2 to rename, marks and drags of several
  sessions, and tooltips for cut-off names.
- The dashboard looks like agterm's on the Mac: a card per session with its status in a chip.
- The dashboard shows the sessions of a WSL or ssh server window too.
- Scripts can open a markdown file as a sidebar row of its own.

Fixes
- A remote window's connection error offers Edit Remotes… to fix the host's record.
- Markdown and diff pages name their file instead of a temporary one.
- No Windows PowerShell profile that fails on a PC where scripts are disabled.
- A session waiting for an answer no longer alerts the phone every few seconds.
