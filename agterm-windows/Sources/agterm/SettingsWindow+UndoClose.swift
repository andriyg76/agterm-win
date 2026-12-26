import AgtermWinKit
import WinSDK
import agtermCore

extension SettingsWindow {
    /// undoClose runs Reopen Closed Item for its chord pressed while Settings has the keyboard, as a Mac's menu chord
    /// works with Settings in front (upstream ce6ef84e8): the keymap's own chord for `undo_close` alone, once per press,
    /// for the window Settings opened over. A field with an edit to undo keeps the chord, which an Edit control reads as
    /// its own undo; its repeats stay the field's too. Called before IsDialogMessage, which would hand the key to the field.
    func undoClose(_ message: MSG) -> Bool {
        guard message.message == UINT(WM_KEYDOWN) || message.message == UINT(WM_SYSKEYDOWN), let window,
              message.hwnd == window || IsChild(window, message.hwnd),
              let chord = Keys.chord(virtualKey: Int32(truncatingIfNeeded: message.wParam)),
              Keys.keymap.isPrimary(chord, for: .undoClose) else { return false }
        if Self.canUndo(GetFocus()) { return false }
        guard message.lParam & (1 << 30) == 0 else { return true }
        let shell = owner.flatMap { NativeApp.shell(for: $0) } ?? NativeApp.localShells.first
        shell?.windowCommand(.undoClose)
        return true
    }

    /// canUndo is whether `control` is an edit field with an edit to undo.
    private static func canUndo(_ control: HWND?) -> Bool {
        guard let control else { return false }
        var buffer = [WCHAR](repeating: 0, count: 16)
        let length = GetClassNameW(control, &buffer, Int32(buffer.count))
        guard String(decoding: buffer.prefix(Int(max(length, 0))), as: UTF16.self).lowercased() == "edit" else { return false }
        return SendMessageW(control, UINT(EM_CANUNDO), 0, 0) != 0
    }
}
