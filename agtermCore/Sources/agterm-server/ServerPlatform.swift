import AgtermServerKit
import ArgumentParser
import Foundation
#if os(Windows)
import WinSDK
#endif

#if os(Windows)
let platformSubcommands: [ParsableCommand.Type] = [Serve.self, InstallHooks.self, Install.self, Start.self, Update.self, Uninstall.self, AutostartCommand.self]
#elseif os(Linux)
let platformSubcommands: [ParsableCommand.Type] = [Serve.self, InstallHooks.self, HealUserManager.self, Update.self]
#else
// a Mac's server is upstream's, which updates through `agtermctl server install` from the app
let platformSubcommands: [ParsableCommand.Type] = [Serve.self, InstallHooks.self, HealUserManager.self]
#endif

#if os(Windows)
let agtermctlExecutable = "agtermctl.exe"
#else
let agtermctlExecutable = "agtermctl"
#endif

#if !os(Windows)
struct HealUserManager: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make a systemd user manager that a mount over XDG_RUNTIME_DIR hides, as WSLg's does, reachable again.",
        discussion: "Exits 0 when its private socket answers at the path, 4 when it stays hidden, 3 when no manager runs."
    )

    static func run() -> Int32 {
        switch UserManagerBus(environment: ProcessInfo.processInfo.environment)?.heal() {
        case .reachable: 0
        case .hidden: 4
        case .absent, nil: 3
        }
    }
}
#endif

#if os(Windows)
// Foundation traps on a missing standard handle, on a write and when Process passes stdin to a helper: a detached start
// has none, and freeing the task's console leaves dead ones, so both read NUL and log to the state directory
private func logToStateDirectory(_ stateDirectory: String) {
    let nul = "NUL".withCString(encodedAs: UTF16.self) {
        CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
    }
    if let nul, nul != INVALID_HANDLE_VALUE { SetStdHandle(STD_INPUT_HANDLE, nul) }
    try? FileManager.default.createDirectory(atPath: stateDirectory, withIntermediateDirectories: true)
    let path = (stateDirectory as NSString).appendingPathComponent("agterm-server.log")
    let log = path.withCString(encodedAs: UTF16.self) {
        // appended across starts; `ServerLog` keeps it to `HostLog`'s two files
        CreateFileW($0, DWORD(FILE_APPEND_DATA), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_ALWAYS),
                    DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    let nulOut = "NUL".withCString(encodedAs: UTF16.self) {
        CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
    }
    guard let log = [log, nulOut].compactMap({ $0 }).first(where: { $0 != INVALID_HANDLE_VALUE }) else { return }
    SetStdHandle(STD_OUTPUT_HANDLE, log)
    SetStdHandle(STD_ERROR_HANDLE, log)
    // the C runtime's descriptors keep the handles it started with; a Swift runtime failure writes to descriptor 2
    let descriptor = _open_osfhandle(intptr_t(bitPattern: log), 0)
    if descriptor >= 0 {
        _dup2(descriptor, 1)
        _dup2(descriptor, 2)
    }
}

/// logWithoutOwnConsole frees a console the server owns, as the logon task gives it, whose window would stay open; started
/// from a shell, it shares that shell's console and keeps it. Call before the server starts: FileHandle.standardError
/// keeps the first handle it reads, and starting reads it.
func logWithoutOwnConsole(stateDirectory: String) {
    var consoleProcesses = [DWORD](repeating: 0, count: 2)
    let standardError = GetStdHandle(STD_ERROR_HANDLE)
    // a task's start can hand over a stale handle value: GetFileType answers unknown for one that names nothing
    if standardError == nil || standardError == INVALID_HANDLE_VALUE || GetFileType(standardError) == DWORD(FILE_TYPE_UNKNOWN) {
        logToStateDirectory(stateDirectory)
    } else if GetConsoleProcessList(&consoleProcesses, 2) == 1, FreeConsole() {
        logToStateDirectory(stateDirectory)
    }
}
#endif
