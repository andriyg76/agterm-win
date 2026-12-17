## New features

- **A sidebar drawn by agterm-win** (#720, #729). The sidebar is no longer Windows' tree control but one agterm-win
  lays out and draws itself, as the Mac's. It scrolls smoothly with the wheel and the keys; typing jumps to a matching
  name; F6 moves the keyboard into the sidebar and back, Left folds and climbs, Right unfolds, Home and End jump. F2
  renames in place (Enter keeps, Esc drops), and a right click or the menu key opens the session or workspace menu.
  Ctrl+click and Shift+click mark sessions, and a drag shows where they land and scrolls when held at an edge. A name
  or info line cut short shows in full in a tooltip (#719). Only a status set with `--blink` pulses, and progress bars
  draw under their row. Screen readers and UI Automation see it as a tree.

## Fixes

- **Edit Remotes… on a remote window's error** (#588, #727). When a remote window's connection ends, its host
  refuses, or its WSL distribution cannot be reached, the notice bar offers Retry, Edit Remotes… and Open Log, so the
  host's `remotes.conf` record is one click away.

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
- Scripts can open a markdown file as a sidebar row of its own.

Fixes
- A remote window's connection error offers Edit Remotes… to fix the host's record.
- A session waiting for an answer no longer alerts the phone every few seconds.
