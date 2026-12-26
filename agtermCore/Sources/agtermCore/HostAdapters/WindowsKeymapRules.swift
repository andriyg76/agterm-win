import Foundation

/// WindowsKeymapRules are agterm-win's keymap checks beyond the shared parser: a binding on a chord Windows keeps for a
/// fixed command never fires, and an action agterm-win does not have is reported. Fork delta: agterm-win's loaded
/// keymap and `agtermctl keymap check` on Windows report the same diagnostics.
public enum WindowsKeymapRules {
    /// actions are the built-ins agterm-win has, in its menu table's order.
    public static let actions: [Action] = [
        .newSession, .newRootSession, .openDirectory, .detachedSessions, .pairPhone, .attachRemote, .attachRemoteAttention, .newRemoteSession, .openRemoteWindow,
        .renameSession, .closeSession, .nextSession, .previousSession, .firstSession, .lastSession, .sessionBack, .sessionForward, .previousVisibleSession, .nextVisibleSession, .toggleSearch,
        .increaseFontSize,
        .decreaseFontSize, .resetFontSize, .sessionPalette, .commandPalette, .customCommandPalette, .showAttention,
        .toggleSplit, .toggleHorizontalSplit, .focusLeftPane, .focusRightPane, .toggleScratch, .toggleOverlay, .reloadPage,
        .quickTerminal, .dashboard, .toggleSidebar, .newWorkspace, .renameWorkspace, .deleteWorkspace, .toggleFlag,
        .toggleFlaggedView, .editFlaggedSessions, .editFocusedWorkspaces, .focusWorkspace, .toggleWorkspaceFilter,
        .previousWorkspace, .nextWorkspace, .newCompanion, .convertCompanion, .toggleWorkspaceCollapse,
        .toggleFullscreen, .toggleTerminalZoom, .reopenRecent, .undoClose, .clearStatus, .duplicateSession,
        .duplicateCompanion, .previousAttentionSession, .nextAttentionSession, .newWindow, .renameWindow,
        .deleteWindow, .previousWindow, .nextWindow, .exposeWindow, .snooze1h, .snooze4h, .snooze8h, .snooze1d,
        .snooze2d, .snooze1w, .goToSnoozed,
    ]

    /// reserved are the fixed chords of commands with no built-in action, by the command's menu title.
    public static let reserved: [Chord: String] = [
        Chord(mods: [.control, .shift], key: "c"): "Copy", Chord(mods: [.control, .shift], key: "v"): "Paste",
        Chord(mods: [.control, .shift], key: "a"): "Select All",
        Chord(mods: [.control], key: "insert"): "Copy", Chord(mods: [.shift], key: "insert"): "Paste",
        Chord(mods: [.option], key: "f4"): "Close Window", Chord(mods: [.control, .shift], key: "q"): "Quit",
        Chord(mods: [.control], key: ","): "Settings…",
        Chord(mods: [.control, .option], key: "s"): "Settings…",
    ]

    /// keybinds are `action`'s menu chord and its alternatives.
    public static func keybinds(of action: Action, in keymap: Keymap) -> [Keybind] {
        (keymap.equivalent(for: action).map { [[$0]] } ?? []) + keymap.sequences(for: action)
    }

    /// diagnostics are what these rules add to the parser's for `keymap`.
    public static func diagnostics(for keymap: Keymap) -> [KeymapDiagnostic] {
        var notes: [KeymapDiagnostic] = []
        for action in actions {
            for keybind in keybinds(of: action, in: keymap) {
                guard let first = keybind.first, let owner = reserved[first] else { continue }
                notes.append(KeymapDiagnostic(line: 0, message: "\(keybind.displayString) for '\(action.rawValue)' is \(owner)'s on Windows"))
            }
        }
        let available = Set(actions)
        let mapped = Set(keymap.builtinOverrides.keys).union(keymap.builtinSequences.keys)
        for action in Action.bindable where mapped.contains(action) && !available.contains(action) {
            notes.append(KeymapDiagnostic(line: 0, message: "'\(action.rawValue)' is not available on Windows"))
        }
        return notes
    }
}
