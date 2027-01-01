import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

// The native Win32 implementation is the only application path:
//   agterm.exe [--wsl <remote>] [--profile <name>]...
//   agterm.exe [--install-server] [--wsl <remote>]
//   agterm.exe --local [<name>]
//   agterm.exe -- <command line>
//   agterm.exe --task <new-session|new-window|quick-terminal|dashboard|recent-sessions|attention>
//
// A remotes.conf remote's agterm-server starts only on `--wsl`, `--install-server`, the menu, or the choice to start it at launch.
// Unless `--install-server` is set, agterm-win probes the remote first and installs or starts agterm-server when needed.
// `--native` is accepted as a compatibility no-op for commands written while the implementation was introduced.
// A custom AGTERM_STATE_DIR isolates a test or second instance, as upstream; AGTERM_WIN_TEST_SCREEN makes a command window write its
// terminal text there when the program exits, then close.
private let environment = ProcessInfo.processInfo.environment
private let isolatedState = ControlResolve.isCustomStateDirectory(environment: environment)
    ? environment["AGTERM_STATE_DIR"].map { URL(fileURLWithPath: $0) } : nil
private let stateDirectory = isolatedState ?? URL(fileURLWithPath: ControlResolve.defaultStateDirectory(environment: environment))
/// legacyStateDirectory is where 0.44.1.11 and earlier kept the state an isolated instance keeps where it is.
let legacyStateDirectory = isolatedState ?? URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? ".").appendingPathComponent("agterm-win")
private let configDirectory = ConfigPaths.configDirectory(setting: nil, stateDir: isolatedState?.path,
                                                          home: FileManager.default.homeDirectoryForCurrentUser)
private let logURL = stateDirectory.appendingPathComponent("agterm-win.log")

private let logWriter = HostLog.Writer(logURL)
LogState.level = LogLevel.starting(arguments: CommandLine.arguments, environment: environment,
                                   settings: try? Data(contentsOf: stateDirectory.appendingPathComponent("native.json")))

/// log appends to agterm-win.log, which a phone's redeem also writes (`HostLog`), when the launch logs at `level`; the line
/// is not even built otherwise.
func log(_ level: LogLevel, _ message: @autoclosure () -> String) {
    guard level <= LogState.level else { return }
    logWriter.append(level == .error || level == .warn ? "\(level.rawValue): \(message())" : message())
}

/// log without a level is what the app did, `debug`.
func log(_ message: @autoclosure () -> String) { log(.debug, message()) }
// agterm.exe has no usable standard error, so agtermCore's diagnostics go to the log (#757)
CoreLog.setSink { log($0.contains("] error: ") ? .error : .debug, $0) }

// the module's own path: launched through an MSIX App Execution Alias, argv[0] is the alias in WindowsApps
private let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()

/// installedFolder is the folder the agents' hooks name: Scoop's `current` junction for a Scoop install, which runs from
/// a folder per version, so an update leaves the hooks, and Codex's approval of them, as they were.
private let installedFolder: URL = {
    let current = executableFolder.deletingLastPathComponent().appendingPathComponent("current")
    let same = current.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
        == executableFolder.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
    return same && FileManager.default.fileExists(atPath: current.path) ? current : executableFolder
}()

/// bundled is `name` beside agterm.exe, as stage.ps1 lays a package out, else `source` in the source tree.
private func bundled(_ name: String, source: String) -> URL {
    let beside = executableFolder.appendingPathComponent(name)
    if FileManager.default.fileExists(atPath: beside.path) { return beside }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(source)
}

/// useLocale reads the interface's texts in Settings ▸ Language's choice, or the Windows language when it follows
/// Windows, and hands the shim its own: before the banner names its first step, and again when the choice changes,
/// for the windows opened after it.
func useLocale(_ chosen: String?) {
    let locales = bundled("locales", source: "Resources/locales")
    guard let manifest = try? LocaleManifest.load(locales.appendingPathComponent("manifest.json")) else {
        log(.error, "locales: no manifest in \(locales.path); the interface shows string keys")
        return
    }
    let tag = LanguageChoice.resolve(chosen: chosen, preferred: SystemLanguage.preferred, homeRegion: SystemLanguage.homeRegion,
                                     manifest: manifest)
    let texts = Localizer.load(tag: tag, manifest: manifest, directory: locales)
    L10n.manifest = manifest
    // a test's marked texts, which a screenshot tells from words the catalog does not hold
    L10n.current = ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_MARK_TEXTS"] == "1" ? texts.marked() : texts
    log("locale: \(texts.tag) (chosen \(chosen ?? "system"))")
    for (key, text) in L10n.current.strings(prefix: "shim.") { nt_set_text(key, Array(text.utf16) + [0]) }
}

/// pageAssets are the markdown and text renderers, the Mac's own files.
let pageAssets = PageAssets(root: bundled("markdown", source: "../agterm/Resources/markdown"))

/// reviewAssets are the review page's files, the Mac's own, beside the markdown renderers they use.
let reviewAssets = ReviewPageShell.Assets(root: bundled("review", source: "../agterm/Resources/review").deletingLastPathComponent())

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

/// localZmx is AGTERM_ZMX_PATH as on agterm-linux, else the zmx.exe stage.ps1 put in zmx\<rev>, the folder zmx\current
/// names, else the source tree's.
func localZmx() -> String {
    if let override = environment["AGTERM_ZMX_PATH"], !override.isEmpty { return override }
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

// Manual installs can overlap a version refresh. Serialize writes to agent configuration.
private let agentHookQueue = DispatchQueue(label: "agterm.agent-hooks", qos: .utility)

/// Explicit installs report their result even when the current version is already installed.
func installAgentHooks(version: String, completion: (@MainActor @Sendable (String) -> Void)? = nil) {
    guard isolatedState == nil else { return }
    let home = FileManager.default.homeDirectoryForCurrentUser
    // a packaged install's own folder is not on PATH and not readable by the agents' shells; its alias is
    let alias = URL(fileURLWithPath: environment["LOCALAPPDATA"] ?? "").appendingPathComponent("Microsoft/WindowsApps/agtermctl.exe")
    let tool = executableFolder.path.contains("WindowsApps") ? alias.path : installedFolder.appendingPathComponent("agtermctl.exe").path
    guard completion != nil || AgentHooksSetup.needsInstall(home: home, version: version, tool: tool) else { return }
    let source = bundled("agent-status", source: "Resources/agent-status")
    let codexHome = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
    let copilotHome = environment["COPILOT_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
    // Foundation resolves Documents as the known folder, where OneDrive redirection puts the PowerShell profiles
    let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    let gitBash = LaunchProfiles.gitBash(environment: environment, fileExists: exists) != nil
    let powerShell7 = LaunchProfiles.powerShell7(environment: environment, fileExists: exists) != nil
    let shellSource = bundled("agent-status/shell", source: "../agterm/Resources/agent-status/shell")
    agentHookQueue.async {
        let policy = AgentHooksSetup.windowsPowerShellPolicy()
        let shells = AgentHooksSetup.Shells(documents: documents, gitBash: gitBash, powerShell7: powerShell7,
                                            windowsPowerShellRunsProfiles: AgentHooksSetup.runsProfiles(executionPolicy: policy))
        let report = AgentHooksSetup.install(home: home, codexHome: codexHome, copilotHome: copilotHome, source: source,
                                             version: version, tool: tool, claudeVersion: AgentHooksSetup.claudeVersion(),
                                             shells: shells, shellSource: shellSource)
        log(.outcome(report.installed), "agent hooks: \(report.installed ? "installed" : "incomplete") for \(version) with \(tool): \(report.lines.joined(separator: " "))")
        if let completion {
            let result = AgentHooksSummary.text(report)
            DispatchQueue.main.async { completion(result) }
        }
    }
}

/// installAgentSkill installs the bundled agent skill for Settings > Agent Status. An isolated instance installs under
/// its state directory and ignores CODEX_HOME, since it never writes the user's agent config.
func installAgentSkill() -> AgentSkillSetup.Outcome {
    let isolated = isolatedState != nil
    let home = isolated ? stateDirectory.appendingPathComponent("agent-home") : FileManager.default.homeDirectoryForCurrentUser
    let codexHome = isolated ? nil : environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
    let outcome = AgentSkillSetup.install(source: bundled("skill", source: "../plugins/agterm/skills/agterm"), home: home, codexHome: codexHome)
    log("agent skill: \(outcome.title): \(outcome.text.split(whereSeparator: \.isNewline).joined(separator: " "))")
    return outcome
}

/// stateLock is held for the process's life: agterm-server and agterm-win share the state directory (#637), and a second
/// process loaded from it would overwrite the owner's saves with its own stale copy.
nonisolated(unsafe) private var stateLock: StateDirectoryLock?

/// isHandOverLaunch is a launch COM made for a console hand-over (#908): `-Embedding`, as COM spells it.
private let isHandOverLaunch = CommandLine.arguments.contains(where: { ["-embedding", "/embedding"].contains($0.lowercased()) })

/// claimStateDirectory exits, saying why, unless this process owns the state directory; whoever took it first serves.
@MainActor
private func claimStateDirectory() {
    let reason: String
    // what the dialog says: the log keeps the English
    var shown: String?
    var held = false
    switch StateDirectoryLock.acquire(directory: stateDirectory) {
    case .owned(let lock):
        stateLock = lock
        // only the state a hand-over asks for: an isolated instance says nothing about agterm-server's hold on it (#928)
        if isolatedState == nil { DefaultTerminal.noticeEnded() }
        // a hand-over that stopped waiting meanwhile went to Windows' own console: nothing is left to serve
        if isHandOverLaunch, !DefaultTerminal.answer(take: true) {
            Startup.abandon()
            exit(0)
        }
        return
    case .heldByAnother:
        // a task clicked while that agterm is still starting reaches it once its app window is up
        if let jumpListTask, handOffWhileStarting(jumpListTask) {
            Startup.abandon()
            exit(0)
        }
        if let launchedLink, handOffWhileStarting(link: launchedLink) {
            Startup.abandon()
            exit(0)
        }
        held = true
        let folder = stateDirectory.path.replacingOccurrences(of: "/", with: "\\")
        reason = L10n.english("startup.alreadyServed", ["folder": folder])
        shown = L10n.t("startup.alreadyServed", ["folder": folder])
    case .unavailable(let detail):
        reason = "agterm cannot claim its state directory: \(detail)"
    }
    log(.error, "agterm-win not starting: \(reason)")
    Startup.abandon()
    // a launch COM made for a console hand-over (#908) ends at once: nobody asked for this window, and a dialog would keep
    // the process (and its files) until dismissed. It turns the hand-over down first, so Windows opens the program in its
    // own console right away rather than after waiting out the class this process would never register.
    if isHandOverLaunch {
        DefaultTerminal.answer(take: false)
        // the program runs in Windows' console by now: the banner that says why comes after it, once (#928). It names
        // agterm-server only when the server is what holds the lock; another holder (an agterm-win still starting) gets
        // none, rather than send the user to the wrong setting
        if !held {
            DefaultTerminal.noticeOnce(held: false)
        } else if DefaultTerminal.serverHoldsState(stateDirectory.appendingPathComponent("agterm.lock")) {
            DefaultTerminal.noticeOnce(held: true)
        } else {
            log(.warn, "default terminal: no banner, as agterm-server is not what holds the state")
        }
    } else {
        _ = AppDialogs.classic(AppDialog.notice(shown ?? reason), owner: nil)
    }
    exit(1)
}

/// handOffWhileStarting(link:) is `handOffWhileStarting` for an `ssh://` link (#909).
private func handOffWhileStarting(link: String) -> Bool {
    for _ in 0..<80 {
        if JumpListHandOff.sendLink(link, stateDirectory: stateDirectory.path) {
            log("ssh links: handed a link to the starting agterm")
            return true
        }
        Sleep(250)
    }
    return false
}

/// handOffWhileStarting hands `task` to the agterm holding the state directory, retrying for a while since one that is
/// still starting has no app window yet; false when none took it, as when agterm-server holds the directory.
private func handOffWhileStarting(_ task: JumpListTask) -> Bool {
    for _ in 0..<80 {
        if JumpListHandOff.send(task, stateDirectory: stateDirectory.path) {
            log("jump list: handed \(task.rawValue) to the starting agterm")
            return true
        }
        Sleep(250)
    }
    return false
}

MainQueue.log = { log($0, $1) }
MainQueue.start()

// a Jump List task hands its name to the agterm already serving this state directory, which runs it, and this process
// ends; with none running, agterm starts and runs it once its windows are open (#833)
private let jumpListTask = JumpListTask.parse(CommandLine.arguments)
if let jumpListTask, JumpListHandOff.send(jumpListTask, stateDirectory: stateDirectory.path) {
    log("jump list: handed \(jumpListTask.rawValue) to the running agterm")
    exit(0)
}

// an `ssh://` link Windows opened agterm with (#909) goes to the running agterm the same way, and this process ends
private let launchedLink = SshLink.launched(CommandLine.arguments)
if let launchedLink, JumpListHandOff.sendLink(launchedLink, stateDirectory: stateDirectory.path) {
    log("ssh links: handed a link to the running agterm")
    exit(0)
}

// a launch COM made for a console hand-over (#908) sees whose console it is before it shows or claims anything (#948):
// agterm-server's own, which its sign-in task gets when agterm is Windows' default terminal, is turned down, and the state
// is left to the server, which is starting to serve it; a hidden program's was turned down already. Either way this
// process ends with nothing left behind, so Windows runs the program in its own console.
// the texts come first: a hand-over's notice (HandOverNotice) is shown before the banner, the state claimed or not
/// startLanguage is Settings ▸ Language as the launch first reads it, before any migration
private let startLanguage = NativeSettings.load(from: stateDirectory.appendingPathComponent("native.json")).general.language
MainActor.assumeIsolated {
    useLocale(startLanguage)
    MenuBarLayout.measure = { title, dpi in nt_title_bar_text_width(dpi, Array(title.utf16) + [0]) }
}
private let heldHandOver = isHandOverLaunch ? DefaultTerminal.hold() : .none
// with none to take (none came in time, or the class could not be registered) it has nothing to serve either, and never
// claims the state unseen
if isHandOverLaunch, heldHandOver == .hidden || heldHandOver == .none { exit(0) }
if case .program(let program) = heldHandOver, program.isEmpty || HandOverClient.isServer(program) {
    // a program Windows would not name could be the server as well, so it is not taken unseen either
    log(.warn, program.isEmpty ? "default terminal: refused a console whose program Windows would not name"
        : "default terminal: agterm-server's own console was handed to agterm; refused it, so the server keeps this PC's sessions")
    DefaultTerminal.answer(take: false)
    exit(0)
}

MainActor.assumeIsolated {
    AddPhoneWindow.log = { log($0, $1) }
    // the windows, the toasts and the Jump List share one AppUserModelID, so it is taken before the banner, the first window
    nt_set_app_id(Array(NativeShell.appUserModelID.utf16) + [0])
    // read ahead of the banner, which shows the icon
    let icon = NativeSettings.load(from: stateDirectory.appendingPathComponent("native.json")).interface
    nt_set_app_icon(icon.icon(installed: NativeApp.installedIcon).group)
    Startup.showBanner()
    // a Live sessions reset's relaunch starts before the quitting window exits, and must not share its state
    if let flag = CommandLine.arguments.firstIndex(of: "--after-reset"), flag + 1 < CommandLine.arguments.count,
       let pid = DWORD(CommandLine.arguments[flag + 1]), let previous = OpenProcess(DWORD(SYNCHRONIZE), false, pid) {
        Startup.phase("startup.waitingPrevious")
        WaitForSingleObject(previous, 60_000)
        CloseHandle(previous)
    }
    // a command window (`--local`, `--`) serves nothing and reads no state
    if !CommandLine.arguments.contains("--local"), !CommandLine.arguments.contains("--") { claimStateDirectory() }
    Startup.phase("startup.readingSettings")
    try? FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    let migrated = StateMigration.run(from: legacyStateDirectory, state: stateDirectory, config: configDirectory)
    nt_install_crash_log(Array(stateDirectory.appendingPathComponent("crash.log").path.utf16) + [0])
    log("agterm-win starting on \(UpdateCheck.hostName)")
    migrated.forEach { log($0) }
    let saved = NativeSettings.load(from: stateDirectory.appendingPathComponent("native.json"))
    // a migrated native.json can carry a language the first read did not see
    if saved.general.language != startLanguage { useLocale(saved.general.language) }
    // Settings ▸ Key Mapping can move keymap.conf and its neighbours; migration still fills the default folder
    Keys.isolatedState = isolatedState?.path
    if let isolatedState { Keys.home = isolatedState.appendingPathComponent("agent-home") }
    let userConfig = Keys.directory(saved.keyMapping)
    Startup.phase("startup.loadingKeys")
    Keys.load(configDirectory: userConfig)
    TerminalAppearance.config = GhosttyConfig.load(configDirectory: userConfig, inheritGlobal: saved.general.inheritsGlobalGhosttyConfig,
                                                   home: Keys.home)
    log(.outcome(TerminalAppearance.config.diagnostics.isEmpty), "ghostty.conf: \(TerminalAppearance.config.diagnostics.count) diagnostic(s)")
    Keys.useRemoteCommands()
    InputLayoutLock.use(saved.keyMapping.terminalInputSource, mode: saved.keyMapping.effectiveInputSourceMode)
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
        // before the launch, so the counters see its connects and first paints
        SavedEnvironment.begin()
        NativeApp.startPerfCountersIfAsked(arguments, version: version, directory: stateDirectory)
        NativeApp.launch(settings: stateDirectory.appendingPathComponent("native.json"), profiles: profiles,
                         version: version, server: server, installServer: installServer)
        // posted after the launch's own first work, so the task finds the windows open; New Window is the launch itself,
        // which opens a window, so a cold start does not add a second one
        if let jumpListTask, jumpListTask != .newWindow { DispatchQueue.main.async { NativeApp.perform(jumpListTask) } }
        if let launchedLink { DispatchQueue.main.async { NativeApp.openSshLink(launchedLink) } }
        // the console host reaches this agterm when it is Windows' default terminal (#908); a launch COM made for a handoff
        // (`-Embedding`) is an ordinary launch that then takes it
        DefaultTerminal.listen { NativeApp.openHandoff($0, command: $1) }
    }
}

var message = MSG()
while GetMessageW(&message, nil, 0, 0) {
    if MainActor.assumeIsolated({ SettingsWindow.current?.undoClose(message) == true }) { continue }
    // Tab, Enter and Esc move through Settings' controls as in a dialog
    if let settings = MainActor.assumeIsolated({ SettingsWindow.current?.handle }), IsDialogMessageW(settings, &message) { continue }
    if let addPhone = MainActor.assumeIsolated({ AddPhoneWindow.current?.handle }), IsDialogMessageW(addPhone, &message) { continue }
    MainActor.assumeIsolated { NativeShell.noteInput(message) }
    if MainActor.assumeIsolated({ NativeShell.handleSessionSwitch(message) }) { continue }
    if MainActor.assumeIsolated({ NativeShell.handleSidebarShortcut(message) }) { continue }
    if MainActor.assumeIsolated({ AskPanel.handleKey(message) }) { continue }
    TranslateMessage(&message)
    DispatchMessageW(&message)
}
log("agterm-win exiting")
