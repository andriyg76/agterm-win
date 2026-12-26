import Foundation
import agtermCore

/// WindowsKeymap is `keymap.conf` as agterm-win runs it: agtermCore's parser and matcher with the Windows defaults
/// (`Action.windowsDefaultChord`), `cmd` meaning the Win key. A chord names the unshifted key on a US
/// layout's position, so Ctrl+Shift+= is `ctrl+shift+=`.
public struct WindowsKeymap: Sendable {
    /// actions are the built-ins agterm-win has, each behind the command it runs.
    public static let actions: [(command: NativeMenu.Command, action: Action)] = [
        (.newSession, .newSession), (.newRootSession, .newRootSession), (.openDirectory, .openDirectory), (.detachedSessions, .detachedSessions), (.pairPhone, .pairPhone), (.attachRemote, .attachRemote), (.attachRemoteAttention, .attachRemoteAttention), (.newRemoteSession, .newRemoteSession), (.openRemoteWindow, .openRemoteWindow), (.renameSession, .renameSession),
        (.closeSession, .closeSession), (.nextSession, .nextSession), (.previousSession, .previousSession), (.firstSession, .firstSession), (.lastSession, .lastSession), (.sessionBack, .sessionBack), (.sessionForward, .sessionForward),
        (.previousVisibleSession, .previousVisibleSession), (.nextVisibleSession, .nextVisibleSession),
        (.find, .toggleSearch), (.fontBigger, .increaseFontSize), (.fontSmaller, .decreaseFontSize), (.fontReset, .resetFontSize),
        (.sessionPalette, .sessionPalette), (.commandPalette, .commandPalette), (.customCommandPalette, .customCommandPalette), (.attentionPalette, .showAttention), (.toggleSplit, .toggleSplit),
        (.toggleHorizontalSplit, .toggleHorizontalSplit), (.focusLeftPane, .focusLeftPane), (.focusRightPane, .focusRightPane),
        (.toggleScratch, .toggleScratch), (.toggleOverlay, .toggleOverlay), (.reloadPage, .reloadPage), (.quickTerminal, .quickTerminal), (.dashboard, .dashboard),
        (.toggleSidebar, .toggleSidebar), (.newWorkspace, .newWorkspace), (.renameWorkspace, .renameWorkspace), (.deleteWorkspace, .deleteWorkspace), (.toggleFlag, .toggleFlag),
        (.toggleFlaggedView, .toggleFlaggedView), (.editFlaggedSessions, .editFlaggedSessions), (.editFocusedWorkspaces, .editFocusedWorkspaces), (.focusWorkspace, .focusWorkspace), (.toggleWorkspaceFilter, .toggleWorkspaceFilter),
        (.previousWorkspace, .previousWorkspace), (.nextWorkspace, .nextWorkspace), (.newCompanion, .newCompanion),
        (.convertCompanion, .convertCompanion), (.toggleWorkspaceCollapse, .toggleWorkspaceCollapse),
        (.toggleFullscreen, .toggleFullscreen), (.toggleTerminalZoom, .toggleTerminalZoom), (.reopenRecent, .reopenRecent),
        (.undoClose, .undoClose), (.clearStatus, .clearStatus), (.duplicateSession, .duplicateSession), (.duplicateCompanion, .duplicateCompanion),
        (.previousAttention, .previousAttentionSession), (.nextAttention, .nextAttentionSession), (.newWindow, .newWindow),
        (.renameWindow, .renameWindow), (.deleteWindow, .deleteWindow), (.previousWindow, .previousWindow), (.nextWindow, .nextWindow),
        (.exposeWindow, .exposeWindow), (.snooze1h, .snooze1h), (.snooze4h, .snooze4h), (.snooze8h, .snooze8h), (.snooze1d, .snooze1d),
        (.snooze2d, .snooze2d), (.snooze1w, .snooze1w), (.goToSnoozed, .goToSnoozed),
    ]

    /// reserved are the fixed chords of commands with no built-in action; a binding on one never fires.
    public static let reserved: [Chord: NativeMenu.Command] = [
        Chord(mods: [.control, .shift], key: "c"): .copy, Chord(mods: [.control, .shift], key: "v"): .paste,
        Chord(mods: [.control, .shift], key: "a"): .selectAll,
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

    /// fixedCommandRepeats is whether a held fixed chord runs its command again on each repeat: Paste and its kin
    /// repeat as native editing does (upstream e5e4db065 leaves Paste's repeats to AppKit); Quit, Settings and closing
    /// the window run once per press.
    public static func fixedCommandRepeats(_ command: NativeMenu.Command) -> Bool {
        [.copy, .paste, .selectAll].contains(command)
    }

    public static func fixedCommand(for chord: Chord, hasSelection: Bool) -> NativeMenu.Command? {
        if chord == Chord(mods: [.control], key: "c"), hasSelection { return .copy }
        return reserved[chord]
    }

    public let keymap: Keymap
    public let diagnostics: [KeymapDiagnostic]
    public let path: String
    private var matcher: KeybindMatcher
    private let binds: [(keybind: Keybind, action: Action)]
    /// held is the chord the last fresh press took and what that key's repeats do (`press(_:repeating:)`).
    private var held: (chord: Chord, repeats: Press)?
    /// aliases are second shipped chords, each kept while its action is bound and nothing else in the file uses the chord.
    static let aliases: [(action: Action, chord: Chord)] = [
        (.closeSession, Chord(mods: [.control], key: "f4")), (.newSession, Chord(mods: [.control, .shift], key: "t")),
    ]

    public init(text: String, path: String = "keymap.conf") {
        let (keymap, diagnostics) = parseKeymap(text)
        self.init(keymap: keymap, diagnostics: diagnostics, path: path)
    }

    public init(keymap: Keymap, diagnostics: [KeymapDiagnostic], path: String) {
        var binds: [(keybind: Keybind, action: Action)] = []
        for (_, action) in Self.actions {
            for keybind in WindowsKeymapRules.keybinds(of: action, in: keymap) where keybind.first.map({ Self.reserved[$0] == nil }) ?? true {
                binds.append((keybind, action))
            }
        }
        let commandChords = Set(keymap.commands.flatMap { parseKeybinds($0.shortcut) ?? [] }.compactMap(\.first))
        for (action, chord) in Self.aliases where !keymap.builtinUnbound.contains(action) && !commandChords.contains(chord)
            && !binds.contains(where: { $0.keybind.first == chord }) {
            binds.append(([chord], action))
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

    public static func command(for action: Action) -> NativeMenu.Command? {
        actions.first { $0.action == action }?.command
    }

    /// shortcuts are the menu labels: each action's first keybind only, so an alias or alternative never lengthens one.
    public var shortcuts: NativeMenu.Shortcuts {
        var labels: NativeMenu.Shortcuts = [:]
        for (command, action) in Self.actions {
            let keybind = binds.first { $0.action == action }?.keybind
            labels[command] = keybind.map { $0.map(Self.label).joined(separator: ", ") } ?? ""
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

    /// press feeds one chord; Esc abandons a pending leader. `repeating` is a key Windows repeats while it is held
    /// (bit 30 of a WM_KEYDOWN): as upstream e5e4db065's KeyboardMonitor, it repeats only a primary shortcut of an
    /// `Action.isRepeatable` step (agtermCore's rule) that is not a function key; any other built-in, a custom command,
    /// a leader and a sequence's tail run once per press, their repeats consumed. A repeat never advances the matcher,
    /// so holding a leader cannot arm it again; a key no binding takes repeats as typing.
    public mutating func press(_ chord: Chord, repeating: Bool = false) -> Press {
        if repeating { return repeatOf(chord) }
        let pending = matcher.isArmed
        if pending, chord.mods.isEmpty, chord.key == "esc" {
            matcher.reset()
            held = (chord, .consumed)
            return .consumed
        }
        let press: Press, repeats: Press
        switch matcher.advance(chord) {
        case .fired(.builtin(let action), _):
            press = Self.command(for: action).map(Press.command) ?? .consumed
            repeats = !pending && action.isRepeatable && !bindableFunctionKeys.contains(chord.key) ? press : .consumed
        case .fired(.command(let id), _):
            press = keymap.commands.first { $0.id == id }.map(Press.custom) ?? .consumed
            repeats = .consumed
        case .armed: press = .consumed; repeats = .consumed
        case .unmatched: press = pending ? .consumed : .pass; repeats = press
        }
        held = press == .pass ? nil : (chord, repeats)
        return press
    }

    /// repeatOf is what a held `chord`'s repeat does: what its press set, else consumed when a binding starts with the
    /// chord (its press went elsewhere, such as to a page) and typing when none does.
    private func repeatOf(_ chord: Chord) -> Press {
        if let held, held.chord == chord { return held.repeats }
        var probe = matcher
        probe.reset()
        if case .unmatched = probe.advance(chord) { return .pass }
        return .consumed
    }

    /// isPrimary is whether `chord` alone runs `action`, as a Mac's menu equivalent does wherever the app has the keyboard.
    public func isPrimary(_ chord: Chord, for action: Action) -> Bool {
        binds.contains { $0.action == action && $0.keybind == [chord] }
    }

    public mutating func cancel() { matcher.reset(); held = nil }

    /// passedOn records that the host gave `chord`'s press to the program after all, as F5 with no page in front or a
    /// window command in a window without one: its repeats go to the program too.
    public mutating func passedOn(_ chord: Chord) {
        if let held, held.chord == chord { self.held = (chord, .pass) }
    }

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

    /// label is a chord as Windows menus write one: Ctrl+Shift+T, Win+Left, F2.
    public static func label(_ chord: Chord) -> String {
        var parts: [String] = []
        if chord.mods.contains(.control) { parts.append("Ctrl") }
        if chord.mods.contains(.command) { parts.append("Win") }
        if chord.mods.contains(.option) { parts.append("Alt") }
        if chord.mods.contains(.shift) { parts.append("Shift") }
        let names = ["tab": "Tab", "space": "Space", "return": "Enter", "delete": "Backspace", "left": "Left", "right": "Right",
                     "up": "Up", "down": "Down", "insert": "Insert"]
        parts.append(names[chord.key] ?? chord.key.uppercased())
        return parts.joined(separator: "+")
    }
}
