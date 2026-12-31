import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

// agterm-server-tray is agterm-server's icon in the notification area (#948): its state at a glance, and a menu to start,
// stop and restart it, pair a phone and open its log. It talks to the server only over its socket and through
// agterm-server.exe's own commands; quitting it leaves the server running.

/// log writes the icon's own lines beside the server's log, at warn and above unless AGTERM_LOG_LEVEL asks for more.
func log(_ level: LogLevel, _ message: @autoclosure () -> String) {
    guard level != .off, !(LogState.level < level) else { return }
    let path = TrayApp.paths.state + #"\agterm-server-tray.log"#
    if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
    guard let handle = FileHandle(forWritingAtPath: path) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data("\(ISO8601DateFormatter().string(from: Date())) [\(level.rawValue)] \(message())\n".utf8))
}

// the pairing window it shares with the app reads its texts from the catalog; everything of the server stays English
let texts = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
    .appendingPathComponent("resources/locales/en.json")
if let english = try? LocaleCatalog.load(texts) { L10n.current = Localizer(tag: LocaleManifest.base, layers: [english]) }

LogState.level = LogLevel.starting(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment, settings: nil)

// one icon per user session: a second start opens the first one's menu, or with --open its window, and leaves
let instance = CreateMutexW(nil, true, Array("Local\\agterm-server-tray".utf16) + [0])
if GetLastError() == DWORD(ERROR_ALREADY_EXISTS) {
    let asked = CommandLine.arguments.contains("--open") ? TrayApp.openWindowMessage : TrayApp.openMessage
    if let running = FindWindowW(Array(TrayApp.className.utf16) + [0], nil) {
        // the first instance may bring its menu or window forward only with this start's leave: Windows gives the
        // foreground to whoever was started from it (a shortcut, Start, Explorer), not to a program in the background
        var first: DWORD = 0
        GetWindowThreadProcessId(running, &first)
        AllowSetForegroundWindow(first)
        PostMessageW(running, asked, 0, 0)
    }
    exit(0)
}

// per-monitor DPI, as agterm runs, so the window and its fonts are sharp at 150 %
nt_init_process()
// main-actor work (each probe's answer, the phones' reading) runs as this loop dispatches, as in agterm
MainQueue.log = { log($0, $1) }
MainQueue.start()
MainActor.assumeIsolated {
    AddPhoneWindow.log = { log($0, $1) }
    TrayApp.shared.start()
    if CommandLine.arguments.contains("--open") { PostMessageW(FindWindowW(Array(TrayApp.className.utf16) + [0], nil), TrayApp.openWindowMessage, 0, 0) }
}

var message = MSG()
while GetMessageW(&message, nil, 0, 0) {
    // Tab, Enter and Esc move through the window's and the Pair a phone dialog's controls
    if let addPhone = MainActor.assumeIsolated({ AddPhoneWindow.current?.handle }), IsDialogMessageW(addPhone, &message) { continue }
    if let server = MainActor.assumeIsolated({ ServerWindow.current?.handle }), IsDialogMessageW(server, &message) { continue }
    TranslateMessage(&message)
    DispatchMessageW(&message)
}
if let instance { CloseHandle(instance) }
