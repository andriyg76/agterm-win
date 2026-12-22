---
paths:
  - "agterm-windows/Sources/**"
  - "agterm-windows/tests/integration/**"
---

## Native Windows UI

- **HiDPI audit on every native change.** Any change that creates, sizes, positions or paints a Win32 window, control,
  font, pen, icon or bitmap (Swift in `agterm-win`, C++ in `NativeShim`) is checked for HiDPI before it ships:
  - every length comes from 96-DPI units through the window's own DPI (`scaled`, `MulDiv(_, dpi, 96)`,
    `draw::scaled`), never a raw pixel literal; a 1 px hairline is the one exception;
  - every font is created for the window's DPI and recreated on `WM_DPICHANGED`; a `STATIC`, `BUTTON` or `EDIT`
    without `WM_SETFONT` draws the bitmap System font, which no DPI scales;
  - state cached in pixels (insets, row heights, layout rects) is recomputed at the new DPI, or derived when used;
  - icons and bitmaps load at the size they are drawn (`nt_window_icons`, `LoadImageW` with the size), not
    `LoadIconW`'s system-DPI 32 px stretched;
  - the change still holds when a window moves between monitors of different scale (`WM_DPICHANGED`, and
    `WM_DPICHANGED_BEFOREPARENT` for children).
  State the audit's result in the PR: what was checked and anything left unscaled on purpose.
- Hosted CI runs at 100% only, so it cannot show a scaling bug. A change to layout or painting is also looked at
  at 150% and 200% on a Windows box (`docs/windows-gate.md`) before it is called verified; the PR says when it was
  not.
- `NativeDraw` (`Sources/NativeShim/NativeDraw.h`) holds what the cards, Settings and the palettes draw (push button,
  check box, switch, spin buttons, drop-down list, field, `Painter`).
  A new drawn control reuses it, so the windows keep one look.
- On Mica (`NativeMica.h`, Windows 11 22H2+) a window's extended frame takes GDI's zero alpha as transparent: whatever
  paints there goes through `mica::Keyed`, which keeps only the background key transparent. An edit draws text outside
  `WM_PAINT`, so no edit sits on Mica.
- The MSVC SDK defines macros the mingw headers do not: `small` (rpcndr.h, through d2d1.h), `near`, `far`,
  `interface`. A mingw syntax check misses them, so name nothing after them.
- Functions only comctl32 6 exports (`TaskDialogIndirect`, `LoadIconWithScaleDown`) are resolved at run time under
  the activation context: the executable has no manifest, and a static import of one fails the process at load.
- An app dialog is an `AppDialog` shown through `NativeShell.present` (or `presentDismissible`), so Settings ▸ Interface ▸ Dialog style picks the
  Classic card or the Terminal ask panel (#311). A new Win32 window for a question, code or confirmation bypasses that
  setting; the Settings window is the one exemption.
- Every user-visible Windows feature ships an integration case that drives it on hosted CI and saves `Save-Snapshot`s of
  each step it shows, in every Dialog style it touches; a remote-capable feature drives a real server
  (`Start-LocalServer`, the runner's sshd), not a test hook. The PR links the `integration-results-<arch>` snapshots
  of a manual `windows.yml` run on its branch, as a pull request's own run skips the cases,
  and it merges only after the user has seen them.
