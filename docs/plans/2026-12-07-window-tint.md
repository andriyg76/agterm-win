# Window tint in the title bar (agterm-win)

The title bar shows the window's custom name beside the app icon, under Settings ▸ Interface ▸ Window name (macOS's
`InterfaceElement.windowName`, default on). An automatic name is not shown, as on a Mac.
`window tint` colors it with `session tint`'s colors and `--on`:

- no tint: the name in the title text color;
- `icon`: a dot, then the name in the title text color;
- `name` or `icon,name`: the name in a capsule of the tint color, dark text unless it falls under 3:1 contrast.

Dot and capsule are Direct2D primitives (`draw::Painter::round`); only the name is text.
The taskbar caption leads with the name.

## Wiring

- Stored per window in `windows.json` (`WindowEntry.tint`); a remote window's tint is kept locally in `WindowBook`.
- Control: `window.tint`, `window new --tint/--tint-on`, read back as `tint`/`tintOn` on `window list`.
  A Mac refuses both (`ControlActionsDefaults`).
- GUI: Tint submenu in the window menu; palette rows `Tint Window: X`.
- Integration case `window-tint` snapshots every step under a dark and a light theme.

## Open

- Placement: beside the icon (built) versus the Mac's end-of-caption composition.
- HiDPI checked by code review only (CI runs at 100%).
