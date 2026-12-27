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

LogState.level = LogLevel.starting(arguments: CommandLine.arguments, environment: ProcessInfo.processInfo.environment, settings: nil)

// one icon per user session: a second start opens the first one's menu and leaves
let instance = CreateMutexW(nil, true, Array("Local\\agterm-server-tray".utf16) + [0])
if GetLastError() == DWORD(ERROR_ALREADY_EXISTS) {
    if let running = FindWindowW(Array(TrayApp.className.utf16) + [0], nil) { PostMessageW(running, TrayApp.openMessage, 0, 0) }
    exit(0)
}

MainActor.assumeIsolated {
    AddPhoneWindow.log = { log($0, $1) }
    TrayApp.shared.start()
}

var message = MSG()
while GetMessageW(&message, nil, 0, 0) {
    // Tab, Enter and Esc move through the Pair a phone dialog's controls
    if let addPhone = MainActor.assumeIsolated({ AddPhoneWindow.current?.handle }), IsDialogMessageW(addPhone, &message) { continue }
    TranslateMessage(&message)
    DispatchMessageW(&message)
}
if let instance { CloseHandle(instance) }
