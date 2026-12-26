import ArgumentParser
import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

/// RelayRedirect is a streaming reply that names a relayed window's command (#763) instead of a stream.
struct RelayRedirect: Error {
    let command: ControlRelayCommand
}

/// RelayRun runs a relayed window's command (#763) with this process's stdio, on the host showing that window for
/// another host's viewer, while this host's app still serves the window. It ends the command's tree once the app
/// refuses or no longer answers, which is its stop condition: an app that dies runs no teardown.
enum RelayRun {
    /// recheckSeconds is how often the app is asked while the command runs.
    static let recheckSeconds: TimeInterval = 3

    /// run runs `command` to its end and returns its exit code; 255 when it could not start or was ended.
    static func run(_ command: ControlRelayCommand, socket: String) -> Int32 {
        guard let name = command.argv.first else { return 255 }
        let client = SocketClient(path: socket, callTimeout: 10)
        var args = ControlArgs()
        args.window = command.window
        args.relay = ControlRelayRequest(kind: .check)
        let check = ControlRequest(cmd: .zmxRelay, target: command.daemon, args: args)
        let serves: @Sendable () -> Bool = { (try? client.send(check))?.response.ok == true }
        let ending = treeEnding()
        nonisolated(unsafe) let process = Process()
        process.executableURL = executable(name)
        process.arguments = Array(command.argv.dropFirst())
        // the viewer's lead belongs to the far attach line, never to whatever this command starts on its own
        var environment = ProcessInfo.processInfo.environment
        for variable in [ZmxLeadAttachment.nonceVariable, ZmxLeadAttachment.claimVariable, ZmxLeadAttachment.reclaimVariable] {
            environment.removeValue(forKey: variable)
        }
        if RelayCatalog.window(ofDirectory: environment["ZMX_DIR"]) != nil { environment.removeValue(forKey: "ZMX_DIR") }
        process.environment = environment
        do { try process.run() } catch {
            StandardError.write("agtermctl: could not start \(name): \(error)\n")
            return 255
        }
        let watch: @Sendable () -> Void = {
            while process.isRunning {
                Thread.sleep(forTimeInterval: recheckSeconds)
                guard process.isRunning else { return }
                guard serves() else {
                    ending()
                    process.terminate()
                    return
                }
            }
        }
        Thread(block: watch).start()
        process.waitUntilExit()
        return process.terminationReason == .uncaughtSignal ? 255 : process.terminationStatus
    }

    /// treeEnding ends the command's whole tree. On Windows this process joins a job of its own before it starts the
    /// command, which everything the command starts then shares: ending only the command left processes it had started
    /// holding the caller's pipes open. Elsewhere the command is ssh, which ends with its child.
    static func treeEnding() -> @Sendable () -> Void {
        #if os(Windows)
        guard let job = CreateJobObjectW(nil, nil) else { return {} }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        guard AssignProcessToJobObject(job, GetCurrentProcess()) else {
            CloseHandle(job)
            return {}
        }
        nonisolated(unsafe) let held = job
        return { TerminateJobObject(held, 255) }
        #else
        return {}
        #endif
    }

    /// executable is `name` as Process needs it: a path as given, else the first PATH directory holding it.
    static func executable(_ name: String) -> URL {
        guard !name.contains("/"), !name.contains("\\") else { return URL(fileURLWithPath: name) }
        let environment = ProcessInfo.processInfo.environment
        #if os(Windows)
        let separator: Character = ";", file = name.contains(".") ? name : name + ".exe"
        #else
        let separator: Character = ":", file = name
        #endif
        for directory in (environment["PATH"] ?? environment["Path"] ?? "").split(separator: separator) where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory)).appendingPathComponent(file)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return URL(fileURLWithPath: file)
    }

    /// ask sends `request` to this host's app and runs the command it answers with; refused, it exits 1 with the reason.
    static func ask(_ request: ControlRequest, socket: String) throws -> Never {
        let reply: SocketReply
        do {
            reply = try SocketClient(path: socket, callTimeout: 10).send(request)
        } catch {
            StandardError.write("agtermctl: this host's agterm does not answer: \(error)\n")
            throw ExitCode(255)
        }
        guard reply.response.ok, let command = reply.response.result?.relay else {
            StandardError.write("agtermctl: \(reply.response.error ?? "the window is not relayed here")\n")
            throw ExitCode.failure
        }
        throw ExitCode(run(command, socket: socket))
    }
}

/// RelayAttach answers zmx's attach CLI, `attach NAME [COMMAND…]`, for a relayed window's pane (#763): its endpoint
/// names this agtermctl with `ZMX_DIR` marking the window, so any viewer's attach line, through agterm-sh or a POSIX
/// shell, reaches it unchanged. NAME is the far daemon's portable name or a Windows host's hash of it; COMMAND is the
/// line's gone guard, run when the window or the pane is no longer served here.
struct RelayAttach: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "attach",
        abstract: "Attach a relayed window's pane through this host to the window's host.",
        shouldDisplay: false)

    @Argument(help: "The daemon the attach line names.")
    var daemon: String

    @Argument(parsing: .captureForPassthrough, help: "The command to run when the pane is gone.")
    var fallback: [String] = []

    func run() throws {
        let environment = ProcessInfo.processInfo.environment
        if let target = InjectRelay.pusher(ofDirectory: environment["ZMX_DIR"]) {
            let socket = try target.socket ?? BasicOptions.parse([]).socketPath()
            throw ExitCode(InjectAttach.run(pusher: target.pusher, daemon: daemon, socket: socket, fallback: fallback))
        }
        guard let window = RelayCatalog.window(ofDirectory: environment["ZMX_DIR"]) else {
            StandardError.write("agtermctl: attach serves only a relayed window's pane (ZMX_DIR=\(RelayCatalog.directoryPrefix)WINDOW)\n")
            throw ExitCode(2)
        }
        let socket = try BasicOptions.parse([]).socketPath()
        let lead = [ZmxLeadAttachment.nonceVariable, ZmxLeadAttachment.claimVariable, ZmxLeadAttachment.reclaimVariable]
            .compactMap { name in environment[name].map { "\(name)=\($0)" } }
        var args = ControlArgs()
        args.window = window.uuidString
        args.relay = ControlRelayRequest(kind: .attach, lead: lead.isEmpty ? nil : lead)
        let reason: String
        do {
            let reply = try SocketClient(path: socket, callTimeout: 10).send(ControlRequest(cmd: .zmxRelay, target: daemon, args: args))
            if reply.response.ok, let command = reply.response.result?.relay { throw ExitCode(RelayRun.run(command, socket: socket)) }
            reason = reply.response.error ?? "the window is not relayed here"
        } catch let exit as ExitCode {
            throw exit
        } catch {
            reason = "this host's agterm does not answer: \(error)"
        }
        StandardError.write("agtermctl: \(reason)\n")
        if let status = RelayRun.runFallback(fallback) { throw ExitCode(status) }
        print("agterm: remote session is gone")
        throw ExitCode.failure
    }
}

extension RelayRun {
    /// runFallback runs an attach line's gone guard with this process's stdio; nil when it names nothing or cannot start.
    static func runFallback(_ argv: [String]) -> Int32? {
        guard let name = argv.first else { return nil }
        let process = Process()
        process.executableURL = executable(name)
        process.arguments = Array(argv.dropFirst())
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
