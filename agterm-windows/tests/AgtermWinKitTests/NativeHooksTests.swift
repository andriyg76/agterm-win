import AgtermWinKit
import Foundation
import Testing
import agtermCore

/// RecordingLauncher starts nothing and remembers each launch, leaving the child running until `exit`.
@MainActor
final class RecordingLauncher: HookLauncher {
    private(set) var launched: [(command: String, kind: ControlEventKind)] = []
    private var exits: [(Int32) -> Void] = []

    func launch(entry: HookEntry, event: ControlEvent, onDeliveryFailure: @escaping @MainActor @Sendable (String) -> Void,
                onExit: @escaping @MainActor @Sendable (Int32) -> Void) throws -> Int32 {
        launched.append((entry.command, event.kind))
        exits.append(onExit)
        return Int32(1000 + launched.count)
    }

    func exitAll(_ status: Int32 = 0) {
        let pending = exits
        exits = []
        pending.forEach { $0(status) }
    }
}

@MainActor
func scratchConfigDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("native-hooks-\(UUID().uuidString)")
}

@MainActor
struct NativeHooksTests {
    private func write(_ text: String, to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: ConfigPaths.hooksPath(configDirectory: directory))
    }

    @Test func aMissingFileMeansNoHooksAndNoDiagnostics() {
        let directory = scratchConfigDirectory()
        let hooks = NativeHooks(launcher: RecordingLauncher(), configDirectory: { directory })
        #expect(hooks.reload() == 0)
        #expect(hooks.list() == ControlHooks(path: ConfigPaths.hooksPath(configDirectory: directory).path, diagnostics: [], hooks: []))
    }

    @Test func reloadParsesTheFileAndCountsItsDiagnostics() throws {
        let directory = scratchConfigDirectory()
        try write("on status echo %AGT_EVENT_STATUS%\nbogus line\non nope x\n", to: directory)
        let hooks = NativeHooks(launcher: RecordingLauncher(), configDirectory: { directory })
        #expect(hooks.reload() == 2)
        let list = hooks.list()
        #expect(list.hooks.map(\.command) == ["echo %AGT_EVENT_STATUS%"] && list.hooks.first?.line == 1)
        #expect(list.diagnostics.map(\.line) == [2, 3])
    }

    @Test func reloadFollowsAMovedConfigDirectory() throws {
        var directory = scratchConfigDirectory()
        let hooks = NativeHooks(launcher: RecordingLauncher(), configDirectory: { directory })
        directory = scratchConfigDirectory()
        try write("on session.closed echo bye\n", to: directory)
        hooks.reload()
        #expect(hooks.list().path == ConfigPaths.hooksPath(configDirectory: directory).path && hooks.list().hooks.count == 1)
    }

    @Test func theStarterIsAllCommentsAndWrittenOnlyOnce() throws {
        let directory = scratchConfigDirectory()
        let hooks = NativeHooks(launcher: RecordingLauncher(), configDirectory: { directory })
        hooks.ensureStarter()
        let path = ConfigPaths.hooksPath(configDirectory: directory)
        #expect(try String(contentsOf: path, encoding: .utf8) == NativeHooks.starter)
        let parsed = parseHooksConf(NativeHooks.starter)
        #expect(parsed.hooks.entries.isEmpty && parsed.diagnostics.isEmpty)
        try Data("on status x\n".utf8).write(to: path)
        hooks.ensureStarter()
        #expect(try String(contentsOf: path, encoding: .utf8) == "on status x\n")
    }

    @Test func recordedEventsReachTheScheduler() throws {
        let directory = scratchConfigDirectory()
        try write("on app.launched echo up\non status echo st\n", to: directory)
        let launcher = RecordingLauncher()
        let hooks = NativeHooks(launcher: launcher, configDirectory: { directory })
        hooks.reload()
        let events = NativeEvents()
        events.onEvent = { hooks.scheduler.dispatch($0) }
        events.launched()
        #expect(launcher.launched.map(\.command) == ["echo up"])
        #expect(hooks.list().hooks.first?.runningPid == 1001)
        launcher.exitAll()
        #expect(hooks.list().hooks.first?.runningPid == nil)
    }

    @Test func aHookLineRunsUnderCmdAsWritten() {
        #expect(NativeHooks.commandLine(#"if "%X%"=="1" echo a & echo b"#, comSpec: #"C:\Windows\system32\cmd.exe"#)
            == #""C:\Windows\system32\cmd.exe" /d /s /c "if "%X%"=="1" echo a & echo b""#)
        #expect(NativeHooks.commandLine("echo a", comSpec: nil) == #""cmd.exe" /d /s /c "echo a""#)
        #expect(NativeHooks.commandLine("echo a", comSpec: "") == #""cmd.exe" /d /s /c "echo a""#)
    }

    @Test func theEnvironmentCarriesTheEventAndFindsAgtermctl() {
        let event = ControlEvent(seq: 3, ts: 0, kind: .status,
                                 window: "W", workspace: "K", session: "S", payload: ControlEventPayload(status: "blocked", host: "box"))
        let environment = NativeHooks.environment(event: event, socket: #"\\.\pipe\agterm"#, stateDirectory: #"C:\state"#,
                                                  cliDirectory: #"C:\agterm"#, base: ["Path": #"C:\Windows"#, "KEEP": "1"])
        #expect(environment["AGT_EVENT_KIND"] == "status" && environment["AGT_EVENT_STATUS"] == "blocked")
        #expect(environment["AGT_EVENT_HOST"] == "box" && environment["AGT_SESSION_ID"] == "S")
        #expect(environment["AGT_WORKSPACE_ID"] == "K" && environment["AGT_WINDOW_ID"] == "W")
        #expect(environment["AGT_SOCKET"] == #"\\.\pipe\agterm"# && environment["AGTERM_STATE_DIR"] == #"C:\state"#)
        #expect(environment["Path"] == #"C:\agterm;C:\Windows"# && environment["KEEP"] == "1")
    }
}
