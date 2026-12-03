# Dialog style: app dialogs as terminal overlays or classic cards

Issue: #311. Fork delta: umputun/agterm has no such setting (macOS uses `NSAlert` sheets; `ask --style` covers only
control-API asks), and upstream is not asked to take it.

## Decisions (Andriy, 2026-12-03)

- Full feature, preference approved: Settings ▸ Interface ▸ **Dialog style**, `Classic` (default) or `Terminal`.
- Anchor, one rule: a Terminal-style dialog shows over the content area of the window it belongs to (session area,
  dashboard and empty window alike); a minimized window is restored first. Classic is used only when the app has no
  window. Quit asks window by window in z-order; the first Cancel stops it.
- The Settings window keeps classic dialogs whatever the style: its messages (agent hooks and skill installs, keymap
  report) are cards. `AppDialogs.present` finds no agterm window for a Settings owner and draws the card.
- Control API: read-back and set. `dialog.style [classic|terminal]` sets it; the tree's top level reports
  `dialogStyle`. An app dialog in the window slot shows in ask read-back marked `origin: app` and refuses
  `ask answer`/`ask cancel` from a client.

## Design

1. **Async.** `AppDialog` (AgtermWinKit) describes a dialog: title, message, buttons, default, cancel and destructive
   ids, optional check row ("Don't ask again"), optional text field, optional link row. `NativeShell.present(_:then:)`
   runs it: Classic calls the card and runs the completion at once (today's order); Terminal opens it in the window
   modal slot as a `PendingAsk` and completes from the panel. Every caller moves to a completion.
   WM_CLOSE, Alt+F4 and Quit keep the window until the answer comes.
2. **Slot.** The dialog occupies `PickController`'s window slot, so a control pick or GUI ask waits behind it as it does
   behind another modal. A third `NativeAsk.Slot` case, `.app`, answers through the dialog's completion; control
   asks never see it.
3. **Card parity.** The card follows `AskNavigation` in both modes: `nt_ask_choice` takes the default, cancel and
   destructive indexes. Esc and the close box pick the cancel button where one exists, Enter the default; a
   destructive confirmation defaults to Cancel, as its `MB_DEFBUTTON2` does today.
4. **About.** Terminal style: version lines as the message, the links as buttons that open and keep the panel up,
   Close as the default and cancel button. No icon.
5. **Check row.** "Don't ask again" is a one-item multi-select `AskForm.choices`; the answer's selection carries it.
6. **Text prompts** (Rename Window, session/workspace rename prompts): `AskForm.input(.line)` with the current name.
7. **Remote.** Server session close and rename go through the same `present`, so they follow the setting.

## Call sites

`nt_ask_choice`: server launch, Live reset, updates. `nt_ask_choice_verified`: quit/close window, clipboard write.
`nt_message_box` confirmations: close server/local session, delete workspace, clear flagged, delete window.
`nt_prompt_text`: rename window. `nt_about_card`: About. Error/notice `nt_message_box` (config warnings, keymap,
new server session failed, Live reset refusal, update messages, agent status outcome) are OK-only notices and follow
the setting too.

## Stages

1. AgtermWinKit: `DialogStyle` in `InterfaceSettings`, `AppDialog` with its classic and ask mappings; tests.
2. NativeShim: card parity (default, cancel, destructive).
3. agterm-win: presenter, `.app` slot, call sites, close/quit chain, Settings ▸ Interface control.
4. agtermCore: `dialog.style` command, tree `dialogStyle`, ask read-back `origin`; CLI, skill, `site/commands.html`,
   `site/docs.html`; tests.
5. Integration cases: a Terminal-style quit confirmation answered by keys, card Esc on a confirmation, `dialog.style`
   set and read back.

## Verification

Only Windows CI builds the app target. HiDPI audit on the Windows box at 150% and 200% before calling it verified
(`.claude/rules/windows-native.md`).
