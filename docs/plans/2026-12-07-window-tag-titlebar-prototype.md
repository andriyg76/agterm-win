# Window tag in the title bar (agterm-win prototype)

Optional per-window marker left of the sidebar toggle: **absent by default**; when set, a **tint swatch** (●) and optional **short label**.

## Layout

- **No tag:** unchanged `TitleBar` geometry.
- **Tag:** `app icon | swatch [label] | sidebar toggle | menu | …`
- **Color only:** narrow swatch; with **sidebar hidden**, the swatch sits between the app icon and the sidebar button.
- **Color + label:** swatch + ellipsized text in the tag strip.

## Prototype wiring (this branch)

- Persisted: `Snapshot.windowTagColor` / `windowTagLabel` → `AppStore.windowTagColor` / `windowTagLabel`.
- Paint: `nt_title_bar_paint` tag parameters; layout in `TitleBar` + `WindowTag.swift`.
- Control: `agtermctl window tag` (`window.tag`) — tint or `clear`, optional `--text` for the label.

## Build and screenshots

From `agterm-windows/` on Windows (Visual Studio / Swift toolchain as for CI):

```powershell
swift build -c debug --product agterm-win
.\.build\debug\agterm-win.exe
agtermctl window tag teal
agtermctl window tag teal --text prod
```

Or:

```powershell
.\scripts\capture-window-tag-prototype.ps1
```

Outputs under `agterm-windows/prototype-shots/window-tag/`.

## Tests

`swift test --filter WindowTagTests` (AgtermWinKit, host-free).

## Not in prototype

- Settings menu / rename UI for the tag
- High-contrast variant
- Taskbar caption includes tag name