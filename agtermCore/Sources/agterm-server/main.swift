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

struct Serve: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Serve the catalog and its sessions (the default).")

    @Option(name: .long, help: "State directory; defaults to AGTERM_STATE_DIR, then $XDG_STATE_HOME/agterm, then ~/.local/state/agterm (on Windows agterm-win's).")
    var stateDir: String?
    @Option(name: .long, help: "The zmx binary; defaults to zmx beside agterm-server.")
    var zmx: String?
    @Option(name: .long, help: "Shell integration and terminfo; defaults to resources/ beside agterm-server.")
    var resources: String?
    @Option(name: .long, help: "The catalog's name; defaults to the host name.")
    var name: String?
    @Option(name: .long, help: "What the log keeps: off, error, warn (the default), debug or trace; else AGTERM_LOG_LEVEL.")
    var logLevel: String?

    func validate() throws {
        guard let logLevel, LogLevel.named(logLevel) == nil else { return }
        throw ValidationError("--log-level takes \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
    }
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
        ServerLog.report("\(error)", .error)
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
#if os(Windows) || os(Linux)
if let update = parsed as? Update { exit(ServerUpdater.run(update, executableDirectory: executableDirectory())) }
#endif
#if os(Windows)
if let install = parsed as? Install { exit(WindowsInstaller.run(executableDirectory: executableDirectory(), icon: install.icon, autostart: install.autostart, here: install.here)) }
if parsed is Start { exit(WindowsInstaller.startInstalled()) }
if let autostart = parsed as? AutostartCommand { exit(WindowsInstaller.autostart(on: autostart.on)) }
if let uninstall = parsed as? Uninstall { exit(WindowsInstaller.uninstall(uninstall, executableDirectory: executableDirectory())) }
#else
if parsed is HealUserManager { exit(HealUserManager.run()) }
#endif
guard let command = parsed as? Serve else { ServerCommand.exit(withError: CleanExit.helpRequest(ServerCommand.self)) }
// replies and streams write with MSG_NOSIGNAL; this covers the pipes to the zmx processes the server runs
#if !os(Windows)
signal(SIGPIPE, SIG_IGN)
#endif

// taken out before anything copies the environment, so the panes' programs never inherit it
let perfCountersAtStart = AgtermServer.takePerfCountersVariable()
LogState.level = command.logLevel.flatMap(LogLevel.named)
    ?? LogLevel.starting(arguments: [], environment: ProcessInfo.processInfo.environment, settings: nil)

let configuration: ServerConfiguration
do {
    configuration = try ServerConfiguration.resolve(
        stateDirectory: command.stateDir, zmxPath: command.zmx, resourcesDirectory: command.resources,
        catalogName: command.name, environment: ProcessInfo.processInfo.environment,
        executableDirectory: executableDirectory())
} catch {
    ServerLog.report("\(error)", .error)
    exit(1)
}

#if os(Windows)
logWithoutOwnConsole(stateDirectory: configuration.stateDirectory)
#endif

let server: AgtermServer
do {
    server = try AgtermServer.start(configuration: configuration, identity: AppIdentity(version: ServerVersion.current))
} catch {
    ServerLog.report("\(error)", .error)
    exit(1)
}
server.adoptReviews()
FilePlaces.shared = FilePlaces(directory: URL(fileURLWithPath: configuration.stateDirectory, isDirectory: true))
ServerLog.report("serving \(configuration.socketPath)", .debug)
if perfCountersAtStart { server.startPerfCounters() }
// `server.stop` (agtermctl server stop, the tray icon's Stop) ends the program as a console stop or SIGTERM does
server.onStopRequest = {
    server.stop()
    exit(0)
}

#if os(Windows)
let retiredSweep = WindowsInstaller.sweepRetired(every: 600)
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
