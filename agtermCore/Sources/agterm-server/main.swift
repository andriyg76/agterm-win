import AgtermServerKit
import ArgumentParser
import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

// ahead of everything: a spawn helper must exec before this process starts threads or opens anything
CleanExec.runIfRequested()

struct ServerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agterm-server",
        abstract: "Run agterm sessions on this host for a Mac's remote window.",
        version: ServerVersion.current,
        subcommands: platformSubcommands,
        defaultSubcommand: Serve.self
    )
}

#if os(Windows)
let platformSubcommands: [ParsableCommand.Type] = [Serve.self, InstallHooks.self, Install.self]
#else
let platformSubcommands: [ParsableCommand.Type] = [Serve.self, InstallHooks.self, HealUserManager.self]
#endif

struct Serve: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Serve the catalog and its sessions (the default).")

    @Option(name: .long, help: "State directory; defaults to AGTERM_STATE_DIR, then $XDG_STATE_HOME/agterm, then ~/.local/state/agterm (on Windows %USERPROFILE%\\.local\\state\\agterm-server).")
    var stateDir: String?
    @Option(name: .long, help: "The zmx binary; defaults to zmx beside agterm-server.")
    var zmx: String?
    @Option(name: .long, help: "Shell integration and terminfo; defaults to resources/ beside agterm-server.")
    var resources: String?
    @Option(name: .long, help: "The catalog's name; defaults to the host name.")
    var name: String?
}

struct InstallHooks: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Install the agent status hooks and the agterm skill for this user, pointing at this server's agtermctl."
    )

    @Option(name: .long, help: "OpenCode's major version, v1 or v2; defaults to what `opencode --version` reports.")
    var opencode: String?
    @Option(name: .long, help: "The hook scripts and the skill; defaults to resources/ beside agterm-server.")
    var resources: String?

    func validate() throws {
        guard let opencode, AgentHooksInstall.OpenCode.Version(rawValue: opencode) == nil else { return }
        throw ValidationError("--opencode takes v1 or v2")
    }
}

struct HealUserManager: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Make a systemd user manager that a mount over XDG_RUNTIME_DIR hides, as WSLg's does, reachable again.",
        discussion: "Exits 0 when its private socket answers at the path, 4 when it stays hidden, 3 when no manager runs."
    )
}

/// The running executable's directory: `/proc/self/exe` or `_NSGetExecutablePath`, resolved, never `argv[0]`.
func executableDirectory() -> String {
    #if os(Windows)
    return Bundle.main.executableURL?.deletingLastPathComponent().path ?? FileManager.default.currentDirectoryPath
    #else
    #if canImport(Darwin)
    var size = UInt32(0)
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size))
    _ = _NSGetExecutablePath(&buffer, &size)
    let resolved = realpath(buffer, nil)
    #else
    let resolved = realpath("/proc/self/exe", nil)
    #endif
    guard let resolved else { return FileManager.default.currentDirectoryPath }
    defer { free(resolved) }
    return (String(cString: resolved) as NSString).deletingLastPathComponent
    #endif
}

#if os(Windows)
let agtermctlExecutable = "agtermctl.exe"
#else
let agtermctlExecutable = "agtermctl"
#endif

// exits 1 when a step was skipped or refused, so an install script can report the hooks as incomplete
func installHooks(_ command: InstallHooks) -> Never {
    let directory = executableDirectory()
    #if os(Windows)
    let report = windowsHookInstall(resources: command.resources ?? (directory as NSString).appendingPathComponent("resources"),
                                    tool: (directory as NSString).appendingPathComponent(agtermctlExecutable))
    print(report.lines.joined(separator: "\n"))
    exit(report.complete ? 0 : 1)
    #else
    let install = ServerHookInstall(
        resourcesDirectory: command.resources ?? (directory as NSString).appendingPathComponent("resources"),
        home: FileManager.default.homeDirectoryForCurrentUser,
        toolPath: (directory as NSString).appendingPathComponent(agtermctlExecutable),
        environment: ProcessInfo.processInfo.environment,
        openCode: command.opencode.flatMap(AgentHooksInstall.OpenCode.Version.init(rawValue:)))
    do {
        let report = try install.run()
        print(report.lines.joined(separator: "\n"))
        exit(report.complete ? 0 : 1)
    } catch {
        FileHandle.standardError.write(Data("agterm-server: \(error)\n".utf8))
        exit(1)
    }
    #endif
}

let parsed: ParsableCommand
do {
    parsed = try ServerCommand.parseAsRoot()
} catch {
    ServerCommand.exit(withError: error)
}
if let install = parsed as? InstallHooks { installHooks(install) }
#if os(Windows)
if parsed is Install { exit(WindowsInstaller.run(executableDirectory: executableDirectory())) }
#else
if parsed is HealUserManager {
    switch UserManagerBus(environment: ProcessInfo.processInfo.environment)?.heal() {
    case .reachable: exit(0)
    case .hidden: exit(4)
    case .absent, nil: exit(3)
    }
}
#endif
guard let command = parsed as? Serve else { ServerCommand.exit(withError: CleanExit.helpRequest(ServerCommand.self)) }
// replies and streams write with MSG_NOSIGNAL; this covers the pipes to the zmx processes the server runs
#if !os(Windows)
signal(SIGPIPE, SIG_IGN)
#endif

let configuration: ServerConfiguration
do {
    configuration = try ServerConfiguration.resolve(
        stateDirectory: command.stateDir, zmxPath: command.zmx, resourcesDirectory: command.resources,
        catalogName: command.name, environment: ProcessInfo.processInfo.environment,
        executableDirectory: executableDirectory())
} catch {
    FileHandle.standardError.write(Data("agterm-server: \(error)\n".utf8))
    exit(1)
}

#if os(Windows)
// Foundation traps on a missing standard handle, on a write and when Process passes stdin to a helper: a detached start
// has none, and freeing the task's console leaves dead ones, so both read NUL and log to the state directory
func logToStateDirectory() {
    let nul = "NUL".withCString(encodedAs: UTF16.self) {
        CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
    }
    if let nul, nul != INVALID_HANDLE_VALUE { SetStdHandle(STD_INPUT_HANDLE, nul) }
    try? FileManager.default.createDirectory(atPath: configuration.stateDirectory, withIntermediateDirectories: true)
    let path = (configuration.stateDirectory as NSString).appendingPathComponent("agterm-server.log")
    let log = path.withCString(encodedAs: UTF16.self) {
        CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(CREATE_ALWAYS),
                    DWORD(FILE_ATTRIBUTE_NORMAL), nil)
    }
    guard let log, log != INVALID_HANDLE_VALUE else { return }
    SetStdHandle(STD_OUTPUT_HANDLE, log)
    SetStdHandle(STD_ERROR_HANDLE, log)
    // the C runtime's descriptors keep the handles it started with; a Swift runtime failure writes to descriptor 2
    let descriptor = _open_osfhandle(intptr_t(bitPattern: log), 0)
    if descriptor >= 0 {
        _dup2(descriptor, 1)
        _dup2(descriptor, 2)
    }
}
// started by the logon task, the server owns a console of its own, whose window would stay open; started from a shell,
// it shares that shell's console and keeps it. Before the server starts: FileHandle.standardError keeps the first handle
// it reads, and starting reads it.
var consoleProcesses = [DWORD](repeating: 0, count: 2)
let standardError = GetStdHandle(STD_ERROR_HANDLE)
let consoleCount = GetConsoleProcessList(&consoleProcesses, 2)
let startHandles = "in=\(String(describing: GetStdHandle(STD_INPUT_HANDLE))) out=\(String(describing: GetStdHandle(STD_OUTPUT_HANDLE))) "
    + "err=\(String(describing: standardError)) type=\(GetFileType(standardError)) consoles=\(consoleCount)"
if standardError == nil || standardError == INVALID_HANDLE_VALUE {
    logToStateDirectory()
} else if consoleCount == 1, FreeConsole() {
    logToStateDirectory()
}
fputs("agterm-server-diag: \(startHandles)\n", stderr)
do {
    try FileHandle.standardError.write(contentsOf: Data("agterm-server-diag: FileHandle ok\n".utf8))
} catch {
    fputs("agterm-server-diag: FileHandle failed \(error) last=\(GetLastError()) now err=\(String(describing: GetStdHandle(STD_ERROR_HANDLE)))\n", stderr)
}
fflush(stderr)
#endif

let server: AgtermServer
do {
    server = try AgtermServer.start(configuration: configuration, identity: AppIdentity(version: ServerVersion.current))
} catch {
    FileHandle.standardError.write(Data("agterm-server: \(error)\n".utf8))
    exit(1)
}
FileHandle.standardError.write(Data("agterm-server: serving \(configuration.socketPath)\n".utf8))

#if os(Windows)
// a console control event (Ctrl+C, Ctrl+Break, the console closing, logoff) is the Windows stop request
SetConsoleCtrlHandler({ _ in
    Task { @MainActor in
        server.stop()
        exit(0)
    }
    return true
}, true)
#else
var stopSources: [DispatchSourceSignal] = []
for number in [SIGTERM, SIGINT] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    // @Sendable: written in top-level code the closure would inherit main-actor isolation, and after dispatchMain
    // libdispatch runs the main queue on another thread
    source.setEventHandler { @Sendable in
        Task { @MainActor in
            server.stop()
            exit(0)
        }
    }
    source.resume()
    stopSources.append(source)
}
#endif
dispatchMain()
