#if os(Windows)
import ArgumentParser
import Foundation
import WinSDK
import agtermCore

/// OverlayJobRunner on Windows supervises one remote overlay job as the POSIX runner does. agterm-win puts a whole
/// Windows command line in the launch context, and the program shares the console sshd gave this ssh session, so the
/// viewer's keys reach it. A job object holds the program's whole tree: a cancel sends Ctrl-C to the console, then ends
/// the job once the grace has passed.
final class OverlayJobRunner: @unchecked Sendable {
    static let defaultGrace: TimeInterval = 3

    private let socket: Int32
    private let grace: TimeInterval
    private let lock = NSLock()
    private var job: HANDLE?
    private var killAt: Date?

    init(socket: Int32, grace: TimeInterval = defaultGrace) {
        self.socket = socket
        self.grace = grace
    }

    func claim(_ job: String, token: String? = nil) throws -> OverlayLaunchContext {
        var args = ControlArgs()
        args.token = token
        try StreamBridge(socket: socket, input: -1, output: -1)
            .open(ControlRequest(cmd: .sessionOverlayJobRun, target: job, args: token == nil ? nil : args))
        guard let line = readLine(), case .context(let context)? = try? JSONDecoder().decode(OverlayJobFrame.self, from: line) else {
            throw SocketClientError("the app sent no launch context")
        }
        return context
    }

    /// Runs `context` to the end and returns the program's exit code, or 127 when it could not be launched.
    func run(_ context: OverlayLaunchContext) -> Int32 {
        let process: HANDLE
        let job: HANDLE
        do {
            (process, job) = try Self.spawn(context.command, cwd: context.cwd, environment: context.environment)
        } catch {
            report(.launchFailed(String(describing: error)))
            return 127
        }
        defer {
            CloseHandle(process)
            CloseHandle(job)
        }
        let canceledEarly: Bool = lock.withLock {
            self.job = job
            return killAt != nil
        }
        report(.started)
        if canceledEarly { interrupt() }
        let listener = Thread { [weak self] in self?.listen() }
        listener.name = "agtermctl.run-job.listen"
        listener.start()
        var killed = false
        while WaitForSingleObject(process, 20) == WAIT_TIMEOUT {
            if let deadline = lock.withLock({ killAt }), !killed, Date() >= deadline {
                TerminateJobObject(job, 1)
                killed = true
            }
        }
        var code: DWORD = 0
        GetExitCodeProcess(process, &code)
        let canceled = lock.withLock { killAt != nil }
        // nothing of the program outlives a canceled report
        if canceled { TerminateJobObject(job, 1) }
        lock.withLock { self.job = nil }
        report(canceled ? .canceled : .exited(Int(Int32(bitPattern: code))))
        return Int32(bitPattern: code)
    }

    /// Stops the program: Ctrl-C now, the whole job once the grace has passed. Safe from any thread and before the
    /// program started, which is then stopped as soon as it does.
    func cancel() {
        let started: Bool = lock.withLock {
            if killAt == nil { killAt = Date().addingTimeInterval(grace) }
            return job != nil
        }
        if started { interrupt() }
    }

    private func interrupt() { GenerateConsoleCtrlEvent(DWORD(CTRL_C_EVENT), 0) }

    private func listen() {
        while let line = readLine() {
            if case .cancel? = try? JSONDecoder().decode(OverlayJobFrame.self, from: line) { cancel() }
        }
    }

    private func report(_ frame: OverlayJobFrame) {
        guard let line = try? frame.line() else { return }
        _ = StreamBridge.sendAll(socket, line)
    }

    private func readLine() -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            guard UnixSocket.read(socket, &byte, 1) == 1 else { return nil }
            if byte == UInt8(ascii: "\n") { return line }
            line.append(byte)
            guard line.count <= PresentationCodec.maxFrameBytes else { return nil }
        }
    }

    /// spawn starts `commandLine` suspended inside a job that ends its whole tree when closed, then lets it run.
    /// The context's variables are set on this process and inherited: a hand-built block failed with error 87.
    private static func spawn(_ commandLine: String, cwd: String, environment: [String: String]) throws -> (HANDLE, HANDLE) {
        guard let job = CreateJobObjectW(nil, nil) else { throw SocketClientError("CreateJobObject failed (\(GetLastError()))") }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE)
        SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits,
                                DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size))
        for (name, value) in environment {
            _ = name.withCString(encodedAs: UTF16.self) { key in value.withCString(encodedAs: UTF16.self) { SetEnvironmentVariableW(key, $0) } }
        }
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        var line = Array(commandLine.utf16) + [0]
        let local = WirePath.fromWire(cwd)
        let directory = FileManager.default.fileExists(atPath: local) ? local : nil
        let created = line.withUnsafeMutableBufferPointer { command in
            withOptionalWide(directory) { folder in
                CreateProcessW(nil, command.baseAddress, nil, nil, false, DWORD(CREATE_SUSPENDED), nil, folder, &startup, &info)
            }
        }
        guard created else {
            let error = GetLastError()
            CloseHandle(job)
            throw SocketClientError("could not start \(commandLine) (error \(error))")
        }
        AssignProcessToJobObject(job, info.hProcess)
        ResumeThread(info.hThread)
        CloseHandle(info.hThread)
        return (info.hProcess, job)
    }
}

private func withOptionalWide<T>(_ string: String?, _ body: (UnsafePointer<WCHAR>?) -> T) -> T {
    guard let string else { return body(nil) }
    let wide = Array(string.utf16) + [0]
    return wide.withUnsafeBufferPointer { body($0.baseAddress) }
}

/// The helper outlives the console's Ctrl-C and Ctrl-Break, which are the program's, and cancels on a close or logoff,
/// which is how a dropped ssh session reaches it. A handler routine, unlike the ignore flag, is not inherited.
nonisolated(unsafe) private var consoleRunner: OverlayJobRunner?

extension Session.Overlay {
    struct RunJob: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "run-job",
            abstract: "Run a remote overlay job this app handed to another Mac.",
            discussion: """
            Run on this PC by the agterm on a Mac, over ssh, when it shows one of this app's overlays: it claims the \
            job, runs its program on that ssh session's console, and reports how it ended. It is not meant to be run \
            by hand. A job that cannot be claimed exits 1 having launched nothing, one whose program cannot be \
            launched exits 127, and otherwise it exits with the program's status.
            """)

        @Argument(help: "The job id the Mac was handed.")
        var job: String

        @Option(name: .long, help: "The offer token the Mac was handed with the job.")
        var token: String?

        @OptionGroup var options: BasicOptions

        func run() throws {
            let socket = try SocketClient(path: options.socketPath()).connect()
            defer { UnixSocket.closeSocket(socket) }
            let runner = OverlayJobRunner(socket: socket)
            let context: OverlayLaunchContext
            do {
                context = try runner.claim(job, token: token)
            } catch let redirect as RelayRedirect {
                throw ExitCode(RelayRun.run(redirect.command, socket: options.socketPath()))
            } catch {
                StandardError.write("error: \(error)\n")
                throw ExitCode.failure
            }
            consoleRunner = runner
            // a parent that ignores Ctrl-C (agterm-sh.exe before #764) hands that to its children; the program must take it again
            SetConsoleCtrlHandler(nil, false)
            SetConsoleCtrlHandler({ event in
                if event != DWORD(CTRL_C_EVENT), event != DWORD(CTRL_BREAK_EVENT) { consoleRunner?.cancel() }
                return true
            }, true)
            let status = runner.run(context)
            throw ExitCode(status)
        }
    }
}
#endif
