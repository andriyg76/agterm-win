---
worth: later
where: agterm-windows/Sources/NativeShim/NativeCard.cpp:add, NativeShim/NativeTree.cpp (rename field), agterm-win/AskPanel.swift, agterm-win/SettingsWindow*.swift, the Direct2D text in NativeShim
added: 2026-12-09
---
# Hebrew and Arabic text in agterm-win's own fields and labels reads in left-to-right order

Every text field (palette and card fields, sidebar rename, the ask panel, Settings) is a Win32 `EDIT`, which shapes
right-to-left scripts and moves the caret through mixed text by itself, but its paragraph direction stays
left-to-right and the text left-aligned. A session named `שלום!` therefore shows as `!שלום`, and a Hebrew name with
a path or number in it reorders its neutral characters. The Direct2D labels (sidebar, title bar, page strip,
notice bar, palette rows) have the same default, `DWRITE_READING_DIRECTION_LEFT_TO_RIGHT`.

Fix, one rule for every surface, as HTML's `dir="auto"`: the direction comes from the text's first strong character.
Fields toggle `WS_EX_RTLREADING | WS_EX_RIGHT` on `EN_CHANGE`; Direct2D layouts set their reading direction and
alignment per string. Ctrl+Left Shift / Ctrl+Right Shift, the `EDIT` control's own direction keys, keep working.
Independent of the UI language: an English interface with a Hebrew session name needs it as much as `he` does.
Unverified on Windows so far: check the claims above in a Debug build before writing the fix.
Mirroring the chrome for a right-to-left UI language is separate, in `docs/plans/2026-12-09-localization.md`.
