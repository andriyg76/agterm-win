# Window tint in the title bar (agterm-win)

The title bar shows the window's custom name beside the app icon, under Settings ▸ Interface ▸ Window name (macOS's
`InterfaceElement.windowName`, default on). An automatic name is not shown, as on a Mac; a server window shows its server's name.
`window tint` colors it with `session tint`'s colors and `--on`:

- no tint: the name in the title text color;
- `icon`: a dot, then the name in the title text color;
- `name` or `icon,name`: the name in a capsule of the tint color, dark text unless it falls under 3:1 contrast.

Dot and capsule are Direct2D primitives (`draw::Painter::round`); only the name is text.
The taskbar caption leads with the name.

## Wiring

- A local window's tint is in `windows.json` (`WindowEntry.tint`). A server window's is agterm-server's `AppStore.windowTint`,
  saved with its store and sent as the catalog's `tint`/`tintOn` and the `window.changed` delta; a viewer predating it skips the delta.
- Control: `window.tint`, `window new --tint/--tint-on`, read back as `tint`/`tintOn` on `window list`.
  agterm-server serves `window.tint` (a viewer sends it as `RemoteOperation.setWindowTint`); a Mac refuses both.
- GUI: Tint submenu in the window menu and the title bar's right-click menu; palette rows `Tint Window: X` and
  `Tint Window: Show On …`. A first tint starts on `SidebarTint.windowPlacement` (name) on every surface.
- The app icon keeps the Windows system menu; the caption's right-click is the window's own menu.
- Integration case `window-tint` snapshots every step under a dark and a light theme.

## Decided

- Placement: beside the app icon, not the Mac's end-of-caption composition.
- A server window always shows its server's name, tinted or not.

## Open

- HiDPI checked by code review only (CI runs at 100%).
