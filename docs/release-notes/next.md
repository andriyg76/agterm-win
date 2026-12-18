## Fixes

- **A wrapped line copies as one line** (#737, #743). Copying a selection ended every screen row with a line break,
  so a line the terminal wrapped at the window's edge pasted as several, split mid-word. It now joins those rows as
  agterm on macOS does. A line break the program printed itself stays, and so do the characters it drew, such as the
  `▎` an agent puts before a quote.
