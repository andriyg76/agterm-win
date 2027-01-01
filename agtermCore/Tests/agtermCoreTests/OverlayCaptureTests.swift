import Foundation
import Testing
@testable import agtermCore

struct OverlayCaptureTests {
    @Test func constantsMatchOverlayContract() {
        #expect(OverlayCapture.cmdEnvKey == "AGTERM_OVL_CMD")
        #expect(OverlayCapture.codeEnvKey == "AGTERM_OVL_CODE")
        #expect(OverlayCapture.shellLine == #": "${AGTERM_OVL_CMD:?overlay command missing}"; ( eval "$AGTERM_OVL_CMD" ); echo $? > "$AGTERM_OVL_CODE""#)
    }

    #if !os(Windows) // runs a POSIX shell
    @Test func shellLineRunsCommandAndWritesStatus() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-overlay-capture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", OverlayCapture.shellLine]
        var env = ProcessInfo.processInfo.environment
        env[OverlayCapture.cmdEnvKey] = "exit 7"
        env[OverlayCapture.codeEnvKey] = tmp.path
        proc.environment = env

        try proc.run()
        proc.waitUntilExit()

        #expect(proc.terminationStatus == 0)
        let text = try String(contentsOf: tmp, encoding: .utf8)
        #expect(OverlayCapture.parseExitCode(text) == 7)
    }
    #endif

    // a dash or zsh `/bin/sh` started with a dash on argv[0] ran ~/.profile before the overlay command
    #if !os(Windows) // runs a POSIX shell
    @Test(arguments: [nil, "", #"case "$0" in -*) exit 9 ;; esac; exit 7"#] as [String?])
    func surfaceCommandRequiresAPayloadAndUsesANonLoginShell(_ command: String?) async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-overlay-surface-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["--noprofile", "--norc", "-c", "exec -l \(OverlayCapture.surfaceCommand)"]
        var env = ProcessInfo.processInfo.environment
        env[OverlayCapture.cmdEnvKey] = command
        env[OverlayCapture.codeEnvKey] = tmp.path
        proc.environment = env

        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }
        let deadline = ContinuousClock.now + .seconds(60)
        while proc.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!proc.isRunning, "overlay shell did not exit")
        guard command?.isEmpty == false else {
            #expect(proc.terminationStatus != 0)
            #expect(!FileManager.default.fileExists(atPath: tmp.path))
            return
        }
        #expect(proc.terminationStatus == 0)
        let text = try String(contentsOf: tmp, encoding: .utf8)
        #expect(OverlayCapture.parseExitCode(text) == 7)
    }
    #endif

    @Test func parseExitCodeTrimsWhitespaceAndRejectsInvalidText() {
        #expect(OverlayCapture.parseExitCode("3\n") == 3)
        #expect(OverlayCapture.parseExitCode("  0  ") == 0)
        #expect(OverlayCapture.parseExitCode("") == nil)
        #expect(OverlayCapture.parseExitCode("not a code") == nil)
    }

    static let originSession = UUID()
    static let sessionEnvironment = SurfaceEnvironment.session(sessionID: originSession, windowID: UUID(),
                                                               workspaceID: UUID(), socketPath: "/tmp/origin.sock",
                                                               programVersion: "9.9.9")

    @Test func theLaunchContextCarriesTheSessionEnvironmentAndTheCommand() {
        let context = OverlayLaunchContext(command: "revdiff", cwd: "/work", sessionEnvironment: Self.sessionEnvironment)

        var expected = Self.sessionEnvironment
        expected[OverlayCapture.cmdEnvKey] = "revdiff"
        #expect(context.environment == expected)
        #expect(context.cwd == "/work")
    }

    @Test func aLocalLaunchDiffersFromTheContextOnlyByTheCodeFile() {
        let context = OverlayLaunchContext(command: "revdiff", cwd: "/work", sessionEnvironment: Self.sessionEnvironment)

        let local = context.localEnvironment(codeFile: "/tmp/x.code")

        #expect(Set(local.keys).subtracting(context.environment.keys) == [OverlayCapture.codeEnvKey])
        #expect(local.filter { context.environment.keys.contains($0.key) } == context.environment)
    }

    @Test func theContextNamesOnlyTheOriginsSessionAndSocket() {
        let context = OverlayLaunchContext(command: "revdiff", cwd: "/work", sessionEnvironment: Self.sessionEnvironment)

        #expect(context.environment["AGTERM_SESSION_ID"] == Self.originSession.uuidString)
        #expect(context.environment["AGTERM_SOCKET"] == "/tmp/origin.sock")
        #expect(context.environment["TERM"] == nil)
        #expect(context.environment[OverlayCapture.codeEnvKey] == nil)
    }

    @Test func theContextSurvivesTheWire() throws {
        let context = OverlayLaunchContext(command: "revdiff --x", cwd: "/work", sessionEnvironment: Self.sessionEnvironment)

        let decoded = try JSONDecoder().decode(OverlayLaunchContext.self, from: try JSONEncoder().encode(context))

        #expect(decoded == context)
    }

    @MainActor
    @Test func anExplicitCwdWinsAndOtherwiseTheSessionsIsUsed() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))

        #expect(OverlayLaunchContext.cwd(explicit: "/var", session: session, homeDirectory: "/home") == "/var")
        #expect(OverlayLaunchContext.cwd(explicit: nil, session: session, homeDirectory: "/home") == "/tmp")
    }
}
