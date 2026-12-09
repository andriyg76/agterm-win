import Foundation
import agtermCore

/// WindowsKeymap is `keymap.conf` as agterm-win runs it: agtermCore's parser and matcher with the Windows defaults
/// (`BuiltinAction.windowsDefaultChord`), `cmd` meaning the Win key. A chord names the unshifted key on a US
/// layout's position, so Ctrl+Shift+= is `ctrl+shift+=`.
public struct WindowsKeymap: Sendable {
    /// actions are the built-ins agterm-win has, each behind the command it runs.
    public static let actions: [(command: NativeMenu.Command, action: BuiltinAction)] = [
        (.newSession, .newSession), (.newRootSession, .newRootSession), (.openDirectory, .openDirectory), (.detachedSessions, .detachedSessions), (.attachRemote, .attachRemote), (.attachRemoteAttention, .attachRemoteAttention), (.newRemoteSession, .newRemoteSession), (.openRemoteWindow, .openRemoteWindow), (.renameSession, .renameSession),
        (.closeSession, .closeSession), (.nextSession, .nextSession), (.previousSession, .previousSession), (.sessionBack, .sessionBack), (.sessionForward, .sessionForward),
        (.find, .toggleSearch), (.fontBigger, .increaseFontSize), (.fontSmaller, .decreaseFontSize), (.fontReset, .resetFontSize),
        (.sessionPalette, .sessionPalette), (.commandPalette, .commandPalette), (.customCommandPalette, .customCommandPalette), (.attentionPalette, .showAttention), (.toggleSplit, .toggleSplit),
        (.toggleHorizontalSplit, .toggleHorizontalSplit), (.focusLeftPane, .focusLeftPane), (.focusRightPane, .focusRightPane),
        (.toggleScratch, .toggleScratch), (.toggleOverlay, .toggleOverlay), (.quickTerminal, .quickTerminal), (.dashboard, .dashboard),
        (.toggleSidebar, .toggleSidebar), (.newWorkspace, .newWorkspace), (.renameWorkspace, .renameWorkspace), (.deleteWorkspace, .deleteWorkspace), (.toggleFlag, .toggleFlag),
        (.toggleFlaggedView, .toggleFlaggedView), (.editFlaggedSessions, .editFlaggedSessions), (.editFocusedWorkspaces, .editFocusedWorkspaces), (.focusWorkspace, .focusWorkspace), (.toggleWorkspaceFilter, .toggleWorkspaceFilter),
        (.previousWorkspace, .previousWorkspace), (.nextWorkspace, .nextWorkspace), (.newCompanion, .newCompanion),
        (.convertCompanion, .convertCompanion), (.toggleWorkspaceCollapse, .toggleWorkspaceCollapse),
        (.toggleFullscreen, .toggleFullscreen), (.toggleTerminalZoom, .toggleTerminalZoom), (.reopenRecent, .reopenRecent),
        (.undoClose, .undoClose), (.clearStatus, .clearStatus), (.duplicateSession, .duplicateSession), (.duplicateCompanion, .duplicateCompanion),
        (.previousAttention, .previousAttentionSession), (.nextAttention, .nextAttentionSession), (.newWindow, .newWindow),
        (.renameWindow, .renameWindow), (.deleteWindow, .deleteWindow), (.previousWindow, .previousWindow), (.nextWindow, .nextWindow),
    ]

    /// reserved are the fixed chords of commands with no built-in action; a binding on one never fires.
    public static let reserved: [Chord: NativeMenu.Command] = [
        Chord(mods: [.control, .shift], key: "c"): .copy, Chord(mods: [.control, .shift], key: "v"): .paste,
        Chord(mods: [.control, .shift], key: "a"): .selectAll, Chord(mods: [.control, .shift], key: "i"): .paste,
        Chord(mods: [.control], key: "insert"): .copy, Chord(mods: [.shift], key: "insert"): .paste,
        Chord(mods: [.option], key: "f4"): .closeWindow, Chord(mods: [.control, .shift], key: "q"): .quit,
        Chord(mods: [.control], key: ","): .settings,
        Chord(mods: [.control, .option], key: "s"): .settings,
    ]

    /// fixedWindowCommand is a fixed chord's command wherever the window has the keyboard (sidebar, dashboard), not only in
    /// a terminal: Quit and Settings. Alt+F4 stays Windows' own close.
    public static func fixedWindowCommand(for chord: Chord) -> NativeMenu.Command? {
        reserved[chord].flatMap { [.quit, .settings].contains($0) ? $0 : nil }
    }

    public static func fixedCommand(for chord: Chord, hasSelection: Bool) -> NativeMenu.Command? {
        if chord == Chord(mods: [.control], key: "c"), hasSelection { return .copy }
        return reserved[chord]
    }

    public let keymap: Keymap
    public let diagnostics: [KeymapDiagnostic]
    public let path: String
    private var matcher: KeybindMatcher
    private let binds: [(keybind: Keybind, action: BuiltinAction)]
    static let closeSessionAlias = Chord(mods: [.control], key: "f4")

    public init(text: String, path: String = "keymap.conf") {
        let (keymap, diagnostics) = parseKeymap(text)
        self.init(keymap: keymap, diagnostics: diagnostics, path: path)
    }

    public init(keymap: Keymap, diagnostics: [KeymapDiagnostic], path: String) {
        var binds: [(keybind: Keybind, action: BuiltinAction)] = []
        for (_, action) in Self.actions {
            for keybind in WindowsKeymapRules.keybinds(of: action, in: keymap) where keybind.first.map({ Self.reserved[$0] == nil }) ?? true {
                binds.append((keybind, action))
            }
        }
        if !keymap.builtinUnbound.contains(.closeSession), !binds.contains(where: { $0.keybind.first == Self.closeSessionAlias }) {
            binds.append(([Self.closeSessionAlias], .closeSession))
        }
        let notes = diagnostics + WindowsKeymapRules.diagnostics(for: keymap)
        let available = Set(Self.actions.map(\.action))
        self.keymap = keymap
        self.diagnostics = notes
        self.path = path
        self.binds = binds
        var repeating = Set(keymap.builtinRepeating.filter(available.contains).map(KeybindTarget.builtin))
        var targets = binds.map { ($0.keybind, KeybindTarget.builtin($0.action)) }
        for command in keymap.commands where !command.shortcut.isEmpty {
            guard let keybinds = parseKeybinds(command.shortcut) else { continue }
            targets += keybinds.map { ($0, .command(command.id)) }
            if command.repeats { repeating.insert(.command(command.id)) }
        }
        matcher = KeybindMatcher(targets, repeating: repeating)
    }

    /// load reads `<configDirectory>/keymap.conf`; a missing file is the defaults.
    public static func load(configDirectory: URL) -> WindowsKeymap {
        let store = KeymapStore(configDirectory: configDirectory)
        let (keymap, diagnostics) = store.load()
        return WindowsKeymap(keymap: keymap, diagnostics: diagnostics, path: store.path.path)
    }

    /// control is what `keymap.list` reads: the actions agterm-win has, the custom commands and every problem the file holds.
    public var control: ControlKeymap {
        var projected = ControlKeymap.project(keymap: keymap, diagnostics: diagnostics, path: path)
        let available = Set(Self.actions.map(\.action.rawValue))
        projected.actions.removeAll { !available.contains($0.action) }
        return projected
    }

    /// command is the custom command named `name`; the parser keeps one per name.
    public func command(named name: String) -> CustomCommand? { keymap.commands.first { $0.name == name } }

    public static func command(for action: BuiltinAction) -> NativeMenu.Command? {
        actions.first { $0.action == action }?.command
    }

    /// shortcuts are the menu labels: each action's chord, and its first sequence when it has no chord.
    public var shortcuts: NativeMenu.Shortcuts {
        var labels: NativeMenu.Shortcuts = [:]
        for (command, action) in Self.actions {
            let keybind = binds.first { $0.action == action }?.keybind
            labels[command] = keybind.map { $0.map(Self.label).joined(separator: ", ") } ?? ""
        }
        if let primary = labels[.closeSession], primary != Self.label(Self.closeSessionAlias),
           binds.contains(where: { $0.action == .closeSession && $0.keybind == [Self.closeSessionAlias] }) {
            labels[.closeSession] = "\(primary) / \(Self.label(Self.closeSessionAlias))"
        }
        return labels
    }

    /// globalHotkey is `global-hotkey`'s chord as RegisterHotKey takes it, which summons the quick terminal from any app.
    public var globalHotkey: Hotkey? { keymap.globalHotkey.flatMap(Self.hotkey) }

    /// usesWinKey is whether a binding starts with the Win key, which only a low-level hook sees.
    public var usesWinKey: Bool { binds.contains { $0.keybind.first?.mods.contains(.command) == true } }

    public enum Press: Equatable, Sendable {
        case command(NativeMenu.Command)
        case custom(CustomCommand)
        /// consumed is a chord the keymap took without a command to run: a leader, or the key that abandoned one.
        case consumed
        case pass
    }

    /// press feeds one chord; Esc abandons a pending leader.
    public mutating func press(_ chord: Chord) -> Press {
        let pending = matcher.isArmed
        if pending, chord.mods.isEmpty, chord.key == "esc" {
            matcher.reset()
            return .consumed
        }
        switch matcher.advance(chord) {
        case .fired(.builtin(let action)): return Self.command(for: action).map(Press.command) ?? .consumed
        case .fired(.command(let id)): return keymap.commands.first { $0.id == id }.map(Press.custom) ?? .consumed
        case .armed: return .consumed
        case .unmatched: return pending ? .consumed : .pass
        }
    }

    public mutating func cancel() { matcher.reset() }

    /// chord is the keymap's name for a key press; nil for a key the grammar has no name for, modifiers included.
    public static func chord(virtualKey key: Int32, control: Bool, alt: Bool, shift: Bool, win: Bool) -> Chord? {
        guard let name = keyName(key) else { return nil }
        var mods: Modifier = []
        if control { mods.insert(.control) }
        if alt { mods.insert(.option) }
        if shift { mods.insert(.shift) }
        if win { mods.insert(.command) }
        return Chord(mods: mods, key: name)
    }

    static func keyName(_ key: Int32) -> String? {
        switch key {
        case 0x41...0x5A: String(UnicodeScalar(UInt8(key + 0x20)))
        case 0x30...0x39: String(UnicodeScalar(UInt8(key)))
        case 0x70...0x83: "f\(key - 0x6F)"
        case 0x08: "delete"
        case 0x09: "tab"
        case 0x0D: "return"
        case 0x1B: "esc"
        case 0x20: "space"
        case 0x25: "left"
        case 0x26: "up"
        case 0x27: "right"
        case 0x28: "down"
        case 0x2D: "insert"
        case 0xBA: ";"
        case 0xBB: "="
        case 0xBC: ","
        case 0xBD: "-"
        case 0xBE: "."
        case 0xBF: "/"
        case 0xC0: "`"
        case 0xDB: "["
        case 0xDC: "\\"
        case 0xDD: "]"
        case 0xDE: "'"
        default: nil
        }
    }

    /// virtualKey is the Windows virtual-key code of a key the grammar names, the inverse of `keyName`.
    public static func virtualKey(_ name: String) -> Int32? {
        (0x08...0xDE).first { keyName(Int32($0)) == name }.map(Int32.init)
    }

    /// Hotkey is a chord as RegisterHotKey takes it: MOD_ALT, MOD_CONTROL, MOD_SHIFT and MOD_WIN, and the virtual key.
    public struct Hotkey: Equatable, Sendable {
        public let modifiers: UInt32
        public let key: UInt32

        public init(modifiers: UInt32, key: UInt32) {
            self.modifiers = modifiers
            self.key = key
        }
    }

    /// hotkey is `global-hotkey`'s chord for RegisterHotKey; nil for a key Windows has no code for here or a chord with no
    /// modifier, which would take the key from every application.
    public static func hotkey(_ chord: Chord) -> Hotkey? {
        guard !chord.mods.isEmpty, let key = virtualKey(chord.key) else { return nil }
        var modifiers: UInt32 = 0x4000  // MOD_NOREPEAT
        if chord.mods.contains(.option) { modifiers |= 0x1 }
        if chord.mods.contains(.control) { modifiers |= 0x2 }
        if chord.mods.contains(.shift) { modifiers |= 0x4 }
        if chord.mods.contains(.command) { modifiers |= 0x8 }
        return Hotkey(modifiers: modifiers, key: UInt32(key))
    }

    /// label is a chord as Windows menus write one, in the UI language: Ctrl+Shift+T, Win+Left, F2.
    public static func label(_ chord: Chord) -> String {
        var parts: [String] = []
        if chord.mods.contains(.control) { parts.append("ctrl") }
        if chord.mods.contains(.command) { parts.append("win") }
        if chord.mods.contains(.option) { parts.append("alt") }
        if chord.mods.contains(.shift) { parts.append("shift") }
        let named: Set = ["tab", "space", "return", "delete", "left", "right", "up", "down", "insert"]
        parts = parts.map { L10n.t("key.\($0)") }
        parts.append(named.contains(chord.key) ? L10n.t("key.\(chord.key)") : chord.key.uppercased())
        return parts.joined(separator: "+")
    }

    /// localized writes a label spelled in English, alternatives split by " / ", in the UI language.
    public static func localized(_ label: String) -> String {
        let keys = ["Ctrl": "ctrl", "Win": "win", "Alt": "alt", "Shift": "shift", "Tab": "tab", "Insert": "insert"]
        return label.components(separatedBy: " / ").map { chord in
            chord.split(separator: "+", omittingEmptySubsequences: false).map { part in
                keys[String(part)].map { L10n.t("key.\($0)") } ?? String(part)
            }.joined(separator: "+")
        }.joined(separator: " / ")
    }
}
