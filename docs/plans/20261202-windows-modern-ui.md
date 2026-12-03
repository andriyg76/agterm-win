# agterm-win modern Settings and dialogs (agwinterm's drawn-card model)

Issue: #241.

The main window stays dark and custom drawn.
Settings, confirmations, prompts and About move off stock comctl32 (Windows 7/10 look) to drawn cards in the
chrome palette, the way agwinterm (`yeroo/agwinterm`, `src/Agwinterm.Win32/Settings.cs`) draws its Settings.

## Decisions

- **Model E, agwinterm's.** Rejected: WinUI 3 (C++/WinRT needs the MSVC STL the shim refuses, plus a Windows App SDK
  runtime; agwinterm's own WinUI 3 front end, `src/Agwinterm.App`, is out of its solution and unshipped), system XAML
  Islands (frozen), WebView2 Settings (looks unlike agwinterm, cold-start latency).
- **Real child windows inside a drawn card.** Text is `Static`, buttons are owner-drawn `Button`, check boxes are
  painted `BS_AUTOCHECKBOX`, fields are `Edit`. UIA and MSAA name and role them for free, and the integration tests keep
  driving them by id. agwinterm paints every widget itself and needs its own UIA tree (`Uia.Tree.cs`); avoid that cost
  until a widget has no Win32 counterpart.
- **Colors** come from `ChromePalette` (terminal theme), like the rest of the chrome: content on `palBg`, footer on
  `chromeBg`, accent from `chromeAccent`. Following the Windows app mode instead is open (see Open questions).
- **The accent button is the one Enter presses now**: the dialog manager's default, which moves with focus between
  buttons as on a native dialog.
- Corners and borders draw through a Direct2D DC render target (antialiased), with GDI `RoundRect` as the fallback.

## Phase 1: dialogs (this change)

- `NativeCard.cpp`: one modal card dialog (`#32770` via `DialogBoxIndirectParamW`) behind
  - `nt_message_box`: drop-in for `MessageBoxW` (`MB_OK`, `MB_OKCANCEL`, `MB_YESNO`, `MB_YESNOCANCEL`,
    `MB_DEFBUTTONn`; returns `IDOK`/`IDCANCEL`/`IDYES`/`IDNO`). Esc follows `MessageBoxW`: OK, Cancel, or nothing for Yes/No.
  - `nt_ask_choice` / `nt_ask_choice_verified`: replaces `TaskDialogIndirect`; buttons keep ids `100 + index`, no Esc.
  - `nt_prompt_text`: Rename Window; edit id 100, OK `IDOK`, Cancel `IDCANCEL`.
- Test contract kept: class `#32770`, body text in `Static` id `0xFFFF`, `TDM_CLICK_BUTTON` (`WM_USER + 102`) presses
  a button by id, `WM_COMMAND` with a button id presses it.
- Layout like a Windows 11 content dialog: 456 DIP wide, 24 DIP padding, 20 px semibold instruction, 14 px body, footer
  band with equal-width buttons right-aligned (stacked full width when a label does not fit), check box under the text.
- Per-monitor DPI: relayout on `WM_DPICHANGED`. DWM: dark title bar by palette, caption color = card (Windows 11).
- Every Swift `MessageBoxW` moves to `nt_message_box`.

Verify: `windows.yml` build plus the integration cases that open dialogs: `clipboard-write`, `live-reset`,
`title-bar` (About, quit question), `palette` (Clear Flagged), `window` (Rename Window), `settings` (Install Agent
Skill report), `wsl` (server question). Screenshot snapshots of each for review.

## Phase 2: About

- A card of its own: app icon, `agterm-win x.y.z (agterm a.b.c)`, build date, links (site, GitHub, licenses) as
  buttons. Keeps `Static` text so `title-bar-about` still reads version and build date.

## Phase 3a: Settings and palettes restyled (second PR)

- `NativeDraw` holds what the cards draw (push button, check box, drop-down list, field, `Painter`), and
  `NativeSkin` draws Settings' own controls with it: the controls, ids and messages stay, so `settings-cases.ps1` keeps
  driving them.
- The tab control becomes a left navigation list (selection pill with an accent bar); clicks and Up/Down map onto its
  own selection, so `TCN_SELCHANGE` and the cases' Right-arrow steps are unchanged.
- Edits and list boxes lose their border for a rounded field drawn by the window around them; an edit with an up-down
  keeps its own. OK reads **Save**.
- Palettes: rounded panel (window region plus antialiased border), the field as the cards', a rounded selection.

## Phase 3b: font sizes and HiDPI (same PR)

- macOS's two separate sizes, `sidebarFontSize` and `interfaceFontSize` (9...20, default 13), on `Appearance`, set in
  Settings ▸ Appearance and previewed like the theme. The rules are agtermCore's: the sidebar row is the size + 15
  (`AppSettings.sidebarRowHeight`), the palette's subtitle, shortcut and width come from `InterfaceMetrics`.
  GUI-only, as on macOS (`settings.md`).
- HiDPI audit: icons load at the window's DPI (`nt_window_icons`), dashboard captions get a DPI font instead of the
  System bitmap font, Settings' field insets follow a monitor-scale change. `.claude/rules/windows-native.md` makes the
  audit part of every native change.

## Phase 3: Settings as a drawn card (#282)

- Settings becomes a card like agwinterm's: left navigation list, sections with captions, rows of label plus control.
- Widgets: toggle (painted `BS_AUTOCHECKBOX`, role check box), dropdown (owner-drawn `ComboBox` first; a drawn popup
  with filter only if the theme list needs it), slider/spin (`Edit` + drawn arrows), color swatch (`ChooseColor`),
  path row (`Edit` + Choose… button), push buttons from Phase 1.
- **Save, not live writes** (owner's decision on #241, unlike agwinterm, which writes each change as it is made):
  - nothing is persisted until **Save**; **Cancel**, Esc and the close box drop every change;
  - theme and font still preview on the terminals while the card is open, and Cancel puts the opening look back;
  - the Key Mapping config folder is an ordinary setting applied on Save (#283);
  - Reload Keymap and Install Agent Skill stay action buttons: they save nothing of the card's.
- Keep it a separate top-level window first (no change to focus routing or overlay slots); moving it inside the main
  window as agwinterm does is a later, separate question.
- Integration: `settings-cases.ps1` drives controls by id; keep ids where a Win32 control remains, and move the rest to
  control-API read-back (`settings` get/set) so tests stop depending on widget messages.
- `SettingsWindow.swift` (~700 lines) splits by tab while it is rebuilt.

## Phase 4: polish

- Mica (`DWMWA_SYSTEMBACKDROP_TYPE`, Windows 11 22H2+) behind cards without a field and Settings' section list, painted through `mica::Keyed`; solid fill on Windows 10, Server and High Contrast (#284).
- High Contrast: system colors (`GetSysColor`) instead of the palette (#285).
- Menus and the DWM border follow the selected theme's palette instead of a hard-coded `ForceDark` (#286); Settings ▸
  Appearance ▸ Always dark terminal and title bar keeps the terminal, title bar, frame and sidebar footer dark.

## Open questions

- Cards follow the terminal-derived palette (now) or the Windows app mode? Decided in #286: the selected theme.
- Settings inside the main window (agwinterm) or a separate window (now)?

## Upstream parity

Upstream macOS uses `NSAlert` and SwiftUI Settings; behavior to match is per dialog (buttons, default, Esc), not look.
Phase 1 changes no answer, default or cancel behavior of any dialog.
