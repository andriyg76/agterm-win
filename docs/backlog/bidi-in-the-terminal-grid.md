---
worth: research
where: libghostty-vt (vendor/ghostty-vt.artifactbundle), the same engine as the macOS agterm
added: 2026-12-09
---
# Right-to-left text in the terminal shows in typing order

Hebrew or Arabic typed at a shell prompt, printed by `ls` or in a git message arrives intact but is drawn cell by cell
in logical order, so every right-to-left word reads backwards. libghostty does no bidirectional layout, and the grid
is libghostty's, not agterm's chrome; the fix for agterm-win's own fields is a separate entry
(`rtl-text-direction-in-native-fields.md`).

Bidi in a terminal conflicts with programs that position the cursor themselves (vim, tmux, agent TUIs), which is why
the freedesktop "BiDi in Terminal Emulators" recommendation splits it into implicit mode for plain output and
explicit mode a program asks for.

Before any work: check ghostty upstream's issues and plans for bidi, and how VTE (which implements part of that
recommendation), Konsole, mlterm and Windows Terminal behave on the same output. A local patch to libghostty-vt
would have to be carried across every pin bump, for agterm and agterm-win alike, so prefer an upstream change.
