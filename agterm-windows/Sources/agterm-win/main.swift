import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

// The native Win32 implementation is the only application path:
//   agterm-win.exe [--wsl <remote>] [--profile <name>]...
//   agterm-win.exe [--install-server] [--wsl <remote>]
//   agterm-win.exe --local [<name>]
//   agterm-win.exe -- <command line>
//
// A remote.properties remote's agterm-server starts only on `--wsl`, `--install-server`, the menu, or the choice to start it at launch.
// Unless `--install-server` is set, agterm-win probes the remote first and installs or starts agterm-server when needed.
// `--native` is accepted as a compatibility no-op for commands written while the implementation was introduced.
// AGTERM_WIN_STATE_DIR isolates a test or second instance; AGTERM_WIN_TEST_SCREEN makes a command window write its
// terminal text there when the program exits, then close.
private let environment = ProcessInfo.processInfo.environment
private let isolatedState = environment["AGTERM_WIN_STATE_DIR"].map { URL(fileURLWithPath: $0) }
private let stateDirectory = isolatedState ?? URL(fileURLWithPath: ControlResolve.defaultStateDirectory(environment: environment))
/// legacyStateDirectory is where 0.44.1.11 and earlier kept the state an isolated instance keeps where it is.
let legacyStateDirectory = isolatedState ?? URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? ".").appendingPathComponent("agterm-win")
private let configDirectory = ConfigPaths.configDirectory(setting: nil, stateDir: isolatedState?.path,
                                                          home: FileManager.default.homeDirectoryForCurrentUser)
private let logURL = stateDirectory.appendingPathComponent("agterm-win.log")
private let logLock = NSLock()

func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    logLock.lock()
    defer { logLock.unlock() }
    if let handle = try? FileHandle(forWritingTo: logURL) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    } else {
        try? Data(line.utf8).write(to: logURL)
    }
}

// the module's own path: launched through an MSIX App Execution Alias, argv[0] is the alias in WindowsApps
private let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()

/// bundled is `name` beside agterm-win.exe, as stage.ps1 lays a package out, else `source` in the source tree.
private func bundled(_ name: String, source: String) -> URL {
    let beside = executableFolder.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: beside.path) { return beside }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(source)
}

/// pageAssets are the markdown and text renderers, the Mac's own files.
let pageAssets = PageAssets(root: bundled("markdown", source: "../agterm/Resources/markdown"))

/// Packaged identity comes from stage.ps1; source builds use the executable's actual modification date.
func appBuildInfo(serverVersion: String) -> AppBuildInfo {
    let metadata = executableFolder.appendingPathComponent("build-info.json")
    if let data = try? Data(contentsOf: metadata), let info = try? JSONDecoder().decode(AppBuildInfo.self, from: data) {
        return info.agtermVersion != nil ? info : AppBuildInfo(version: info.version, agtermVersion: serverVersion,
                                                               buildDate: info.buildDate, branch: info.branch,
                                                               pullRequest: info.pullRequest)
    }
    let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    let attributes = try? FileManager.default.attributesOfItem(atPath: executable.path)
    let date = (attributes?[.modificationDate] as? Date).map { ISO8601DateFormatter().string(from: $0) }
    return AppBuildInfo(version: serverVersion, agtermVersion: serverVersion, buildDate: date)
}

/// licensesFolder is stage.ps1's `licenses` beside the executable, nil in a source build.
func licensesFolder() -> String? {
    let folder = executableFolder.appendingPathComponent("licenses")
    var directory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory), directory.boolValue else { return nil }
    return (folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? folder.path).replacingOccurrences(of: "/", with: "\\")
}

/// localZmx is the zmx.exe stage.ps1 put in zmx\<rev>, the folder zmx\current names, else the source tree's.
func localZmx() -> String {
    let packaged = executableFolder.appendingPathComponent("zmx")
    if let current = try? String(contentsOf: packaged.appendingPathComponent("current"), encoding: .utf8),
       let rev = current.split(whereSeparator: \.isNewline).first {
        return packaged.appendingPathComponent(String(rev)).appendingPathComponent("zmx.exe").path
    }
    return bundled("zmx.exe", source: "vendor/zmx/zmx.exe").path
}

/// The agterm-server release this build vouches for (`SERVER_RELEASE`) and the sha256 recorded for its tarballs.
func serverRelease() throws -> (version: String, checksums: String) {
    let line = try String(contentsOf: bundled("SERVER_RELEASE", source: "SERVER_RELEASE"), encoding: .utf8)
    guard let release = ServerInstall.Release(line) else {
        throw NSError(domain: "agterm-win", code: 1, userInfo: [NSLocalizedDescriptionKey: "SERVER_RELEASE is not `<owner>/<repo> <version>`"])
    }
    let checksums = try String(contentsOf: bundled(ServerInstall.checksumFile,
                                                    source: "vendor/server/\(ServerInstall.checksumFile)"), encoding: .utf8)
    return (release.version, checksums)
}

/// installAgentHooks puts the Claude Code and Codex status adapters in place on the first run and on each new version
/// or agtermctl path. An isolated instance never writes the user's agent config, as a Mac's Debug build must not.
private func installAgentHooks(version: String) {
    guard environment["AGTERM_WIN_STATE_DIR"] == nil else { return }
    let home = FileManager.default.homeDirectoryForCurrentUser
    // a packaged install's own folder is not on PATH and not readable by the agents' shells; its alias is
    let alias = URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? "").appendingPathComponent("Microsoft/WindowsApps/agtermctl.exe")
    let tool = executableFolder.path.contains("WindowsApps") ? alias.path : executableFolder.appendingPathComponent("agtermctl.exe").path
    guard AgentHooksSetup.needsInstall(home: home, version: version, tool: tool) else { return }
    let source = bundled("agent-status", source: "Resources/agent-status")
    let codexHome = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
    let copilotHome = environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    DispatchQueue.global(qos: .utility).async {
        let report = AgentHooksSetup.install(home: home, codexHome: codexHome, copilotHome: copilotHome, source: source,
                                             version: version, tool: tool)
        log("agent hooks: \(report.installed ? "installed" : "incomplete") for \(version) with \(tool): \(report.lines.joined(separator: " "))")
    }
}

/// installAgentSkill installs the bundled agent skill for Settings > Agent Status. An isolated instance installs under
/// its state directory and ignores CODEX_HOME, since it never writes the user's agent config.
func installAgentSkill() -> AgentSkillSetup.Outcome {
    let isolated = environment["AGTERM_WIN_STATE_DIR"] != nil
    let home = isolated ? stateDirectory.appendingPathComponent("agent-home") : FileManager.default.homeDirectoryForCurrentUser
    let codexHome = isolated ? nil : environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
    let outcome = AgentSkillSetup.install(source: bundled("skill", source: "../plugins/agterm/skills/agterm"), home: home, codexHome: codexHome)
    log("agent skill: \(outcome.title): \(outcome.text.split(whereSeparator: \.isNewline).joined(separator: " "))")
    return outcome
}

// Swift's main actor is the main dispatch queue, which nothing drains while a Win32 message loop blocks; these are
// the hooks CoreFoundation's run loop uses for the same purpose on Windows.
@_silgen_name("_dispatch_get_main_queue_handle_4CF") private func mainQueueHandle() -> HANDLE?
@_silgen_name("_dispatch_main_queue_callback_4CF") private func drainMainQueue(_ message: UnsafeMutableRawPointer?)

MainActor.assumeIsolated {
    Startup.showBanner()
    // a Live sessions reset's relaunch starts before the quitting window exits, and must not share its state
    if let flag = CommandLine.arguments.firstIndex(of: "--after-reset"), flag + 1 < CommandLine.arguments.count,
       let pid = DWORD(CommandLine.arguments[flag + 1]), let previous = OpenProcess(DWORD(SYNCHRONIZE), false, pid) {
        Startup.phase("Waiting for the previous agterm to quit")
        WaitForSingleObject(previous, 60_000)
        CloseHandle(previous)
    }
    Startup.phase("Reading settings")
    try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    let migrated = StateMigration.run(from: legacyStateDirectory, state: stateDirectory, config: configDirectory)
    nt_install_crash_log(Array(stateDirectory.appendingPathComponent("crash.log").path.utf16) + [0])
    log("agterm-win starting on \(UpdateCheck.hostName)")
    migrated.forEach(log)
    let saved = NativeSettings.load(from: stateDirectory.appendingPathComponent("native.json"))
    // Settings ▸ Key Mapping can move keymap.conf and its neighbours; migration still fills the default folder
    Keys.isolatedState = isolatedState?.path
    if let isolatedState { Keys.home = isolatedState.appendingPathComponent("agent-home") }
    let userConfig = Keys.directory(saved.keyMapping)
    Startup.phase("Loading key mapping and terminal config")
    Keys.load(configDirectory: userConfig)
    TerminalAppearance.config = GhosttyConfig.load(configDirectory: userConfig, inheritGlobal: saved.general.inheritsGlobalGhosttyConfig,
                                                   home: Keys.home)
    log("ghostty.conf: \(TerminalAppearance.config.diagnostics.count) diagnostic(s)")
    Keys.useRemoteCommands()
    InputLayoutLock.use(saved.keyMapping.terminalInputSource)
    // the agtermctl this app runs (server install) resolves the same state directory, and with it remote.properties
    _ = SetEnvironmentVariableW(Array("AGTERM_STATE_DIR".utf16) + [0], Array(stateDirectory.path.utf16) + [0])
    TerminalAppearance.themes = TerminalThemes(userDirectory: userConfig.appendingPathComponent("themes"),
                                               bundledDirectory: bundled("themes", source: "Resources/themes"))
    // a window without the sidebar draws and takes the mouse as Settings say too
    TerminalAppearance.use(saved.appearance)
    NativeTerminal.rightClickPastes = saved.general.rightClickPastes
    NativeTerminal.scrollLines = saved.general.scrollLines

    let arguments = CommandLine.arguments
    if let flag = arguments.firstIndex(of: "--local") {
        let name = flag + 1 < arguments.count ? arguments[flag + 1] : "agterm"
        NativeTerminal.open(commandLine: "\"\(localZmx())\" attach \(name)")
        Startup.windowShown()
    } else if let separator = arguments.firstIndex(of: "--") {
        let command = arguments[(separator + 1)...].joined(separator: " ")
        NativeTerminal.open(commandLine: command.isEmpty ? "powershell.exe" : command)
        Startup.windowShown()
    } else {
        let flag = arguments.firstIndex(of: "--wsl")
        let installServer = arguments.contains("--install-server")
        // --install-server names its distribution with --wsl, Ubuntu when it does not
        let server = flag.flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } ?? (installServer ? "Ubuntu" : nil)
        let profiles = arguments.indices
            .filter { arguments[$0] == "--profile" && $0 + 1 < arguments.count }
            .map { arguments[$0 + 1] }
        let version = (try? serverRelease().version) ?? "dev"
        installAgentHooks(version: version)
        NativeApp.launch(settings: stateDirectory.appendingPathComponent("native.json"), profiles: profiles,
                         version: version, server: server, installServer: installServer)
    }
}

var queueHandle = mainQueueHandle()
var message = MSG()
loop: while true {
    let woke = MsgWaitForMultipleObjectsEx(queueHandle == nil ? 0 : 1, &queueHandle, INFINITE, DWORD(QS_ALLINPUT),
                                           DWORD(MWMO_INPUTAVAILABLE))
    if queueHandle != nil, woke == WAIT_OBJECT_0 { drainMainQueue(nil) }
    while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) {
        if message.message == UINT(WM_QUIT) { break loop }
        // Tab, Enter and Esc move through Settings' controls as in a dialog
        if let settings = MainActor.assumeIsolated({ SettingsWindow.current?.handle }), IsDialogMessageW(settings, &message) { continue }
        if MainActor.assumeIsolated({ NativeShell.handleSidebarShortcut(message) }) { continue }
        if MainActor.assumeIsolated({ AskPanel.handleKey(message) }) { continue }
        TranslateMessage(&message)
        DispatchMessageW(&message)
    }
}
log("agterm-win exiting")
