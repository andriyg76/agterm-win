## Fixes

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

## Store

What's new since 0.49.2

Fixes
- Markdown pages opened through a short Windows path show their pictures and links.
- A reopened session or window runs its pinned restore command again.
