import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Keys is the keymap every terminal, the sidebar and the shell's Win-key hook consult: loaded at start, again on
/// Reload Keymap.
@MainActor
enum Keys {
    private(set) static var configDirectory = URL(fileURLWithPath: ".")
    /// isolatedState is a custom AGTERM_STATE_DIR, whose `config` folder is the default one.
    static var isolatedState: String?
    /// home holds the global Ghostty config; an isolated instance's is under its state directory.
    static var home = FileManager.default.homeDirectoryForCurrentUser
    static var keymap = WindowsKeymap(text: "")
    /// onReload lets the windows refresh what follows the keymap, the Win-key hook among it.
    static var onReload: (() -> Void)?

    static func load(configDirectory: URL) {
        self.configDirectory = configDirectory
        keymap = WindowsKeymap.load(configDirectory: configDirectory)
        log(.outcome(keymap.diagnostics.isEmpty), "keymap: \(keymap.path), \(keymap.diagnostics.count) diagnostic(s)")
    }

    /// directory is the folder `settings` name, resolved as macOS resolves it.
    static func directory(_ settings: KeyMappingSettings) -> URL {
        settings.directory(stateDir: isolatedState, home: FileManager.default.homeDirectoryForCurrentUser)
    }

    /// useRemoteCommands points the remote commands at this folder's remotes.conf, first moving an old remote.properties
    /// or macOS-format remotes.conf into it once.
    static func useRemoteCommands() {
        let notes = RemotesMigration.run(configDirectory: configDirectory)
        for note in notes { log(.warn, "remotes: \(note)") }
        if !notes.isEmpty { NativeApp.remotesNotice = NoticeBar.Message(source: "remotes", text: notes.joined(separator: "; "), severity: .info) }
        RemoteCommands.use(configDirectory: configDirectory) { diagnostics in
            for diagnostic in diagnostics { log(.warn, "\(RemoteCommands.fileName) line \(diagnostic.line): \(diagnostic.message)") }
        }
    }

    /// move points the keymap and remote commands at `directory`, as macOS's Key Mapping folder choice does; the
    /// launch profiles and restore denylist follow on their next read.
    static func move(to directory: URL) {
        load(configDirectory: directory)
        onReload?()
        useRemoteCommands()
    }

    /// reload reads the file again, says what it found wrong unless `quiet`, and returns how many problems it found.
    @discardableResult
    static func reload(owner: HWND?, quiet: Bool = false) -> Int {
        load(configDirectory: configDirectory)
        onReload?()
        if !quiet { report(owner) }
        return keymap.diagnostics.count
    }

    /// report shows the file's problems, nothing when there are none.
    static func report(_ owner: HWND?) {
        let diagnostics = keymap.diagnostics
        guard !diagnostics.isEmpty else { return }
        let lines = diagnostics.prefix(12).map { $0.line > 0 ? "line \($0.line): \($0.message)" : $0.message }
        let text = "\(keymap.path)\n\n" + lines.joined(separator: "\n") + (diagnostics.count > 12 ? "\n…" : "")
        AppDialogs.present(.notice(text, caption: "agterm keymap"), owner: owner)
    }

    /// edit opens keymap.conf with what Windows opens .conf files with, else Open with, writing the commented starter
    /// first when there is no file.
    static func edit(owner: HWND?) {
        let path = KeymapStore(configDirectory: configDirectory).path
        if !FileManager.default.fileExists(atPath: path.path) {
            try? FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
            try? Data(ConfigPaths.starterKeymapConf().utf8).write(to: path)
        }
        NativeShell.openInEditor(path, owner: owner)
    }

    /// chord names a key with the modifiers held for the message being handled.
    static func chord(virtualKey: Int32) -> Chord? {
        WindowsKeymap.chord(virtualKey: virtualKey, control: GetKeyState(VK_CONTROL) < 0, alt: GetKeyState(VK_MENU) < 0,
                            shift: GetKeyState(VK_SHIFT) < 0, win: GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0)
    }
}

/// WinKeyHook sees Win chords before the Windows shell takes them, while the keymap binds one. It swallows only a
/// bound chord pressed with agterm in front, and posts its command so nothing modal runs inside the hook.
@MainActor
enum WinKeyHook {
    private static var hook: HHOOK?
    /// owns is whether a foreground window is an agterm window, the one a taken chord's command goes to.
    static var owns: (HWND) -> Bool = { _ in false }
    static let commandMessage = UINT(WM_APP + 21)

    static func update() {
        if Keys.keymap.usesWinKey, hook == nil {
            hook = SetWindowsHookExW(WH_KEYBOARD_LL, lowLevelKeyboard, GetModuleHandleW(nil), 0)
            log(.outcome(hook != nil), "keymap: Win-key hook \(hook == nil ? "failed: \(GetLastError())" : "installed")")
        } else if !Keys.keymap.usesWinKey, let installed = hook {
            UnhookWindowsHookEx(installed)
            hook = nil
        }
    }

    static func remove() {
        if let hook { UnhookWindowsHookEx(hook) }
        hook = nil
    }

    /// down are the keys the hook saw pressed and not yet released: a low-level hook's repeats carry no repeat bit.
    private static var down: Set<Int32> = []

    fileprivate static func released(_ key: Int32) { down.remove(key) }

    fileprivate static func take(_ key: Int32) -> Bool {
        let repeating = !down.insert(key).inserted
        let held = { (key: Int32) in GetAsyncKeyState(key) < 0 }
        guard held(VK_LWIN) || held(VK_RWIN), let window = GetForegroundWindow(), owns(window),
              let chord = WindowsKeymap.chord(virtualKey: key, control: held(VK_CONTROL), alt: held(VK_MENU), shift: held(VK_SHIFT), win: true)
        else { return false }
        switch Keys.keymap.press(chord, repeating: repeating) {
        case .pass: return false
        case .consumed: break
        case .command(let command): PostMessageW(window, commandMessage, WPARAM(command.rawValue), 0)
        case .custom(let command):
            // a low-level hook must return at once, so the command starts after it
            DispatchQueue.main.async { MainActor.assumeIsolated { NativeApp.shells.first { $0.window == window }?.runCustomCommand(command, sessionless: true) } }
        }
        // a key the shell sees between Win's press and release keeps Start from opening on the release
        keybd_event(0xE8, 0, 0, 0)
        keybd_event(0xE8, 0, DWORD(KEYEVENTF_KEYUP), 0)
        return true
    }
}

private let injectedFlag = DWORD(0x10)  // LLKHF_INJECTED

private let lowLevelKeyboard: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, wParam == WPARAM(WM_KEYUP) || wParam == WPARAM(WM_SYSKEYUP),
       let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)) {
        MainActor.assumeIsolated { WinKeyHook.released(Int32(info.pointee.vkCode)) }
    }
    if code == HC_ACTION, wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN),
       let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)), info.pointee.flags & injectedFlag == 0,
       MainActor.assumeIsolated({ WinKeyHook.take(Int32(info.pointee.vkCode)) }) {
        return 1
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}
