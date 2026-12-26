## New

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
- **`agtermctl insert --submit` presses Return after the text** (upstream edb3af67e). In a page's field, once the text is in,
  Return is pressed there as the Return key does, so a chat box sends it or a form submits. Exit 3 means the text went
  in but Return was not pressed; do not insert it again.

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

## Store

What's new since 0.49.2

New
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
