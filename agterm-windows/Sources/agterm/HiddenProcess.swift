import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// A console program on pipes with no console window. Foundation's Process gives a console child of this GUI-subsystem
/// app a console of its own, which Windows shows as a separate terminal window (Windows Terminal when it is the default).
final class HiddenProcess {
    // ProcThreadAttributeValue(2, FALSE, TRUE, FALSE): PROC_THREAD_ATTRIBUTE_HANDLE_LIST
    private static let handleListAttribute = DWORD_PTR(0x0002_0002)

    private let process: HANDLE
    private var input: HANDLE?
    private let output: HANDLE?
    private let errors: HANDLE?
    /// errorsOverlapped is stderr on a named pipe whose ends are both overlapped (`SshErrorPipe`), read with an OVERLAPPED.
    private let errorsOverlapped: Bool

    /// End is one of the child's standard handles: a pipe this side reads or writes, or an existing file.
    private enum End {
        case pipe
        case file(String)
        /// overlappedPipe is a named pipe the child writes through an overlapped handle, for ssh's stderr (`SshErrorPipe`)
        case overlappedPipe
    }

    /// `input` is a file for the child's stdin, else a pipe `write` feeds. `captureErrors` false sends its stderr to NUL;
    /// true leaves it for `readErrorsToEnd`. A nil `environment` passes this process's own. `endsWithApp` puts the child in
    /// a job the app's exit closes, so a hung remote command does not outlive it; what it starts breaks away, so a server
    /// it launches keeps running.
    convenience init(commandLine: String, input file: URL? = nil, captureErrors: Bool, environment: [String: String]? = nil,
                     endsWithApp: Bool = false) throws {
        try self.init(commandLine: commandLine, input: file.map { .file($0.path) } ?? .pipe, output: .pipe,
                      errors: captureErrors ? (SshErrorPipe.applies(to: commandLine) ? .overlappedPipe : .pipe) : .file("NUL"),
                      environment: environment, directory: nil)
        if endsWithApp, let job = Self.appJob { AssignProcessToJobObject(job, process) }
    }

    private static let appJob: HANDLE? = {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        limits.BasicLimitInformation.LimitFlags = DWORD(JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_SILENT_BREAKAWAY_OK)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits,
                                      DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)) else {
            CloseHandle(job)
            return nil
        }
        return job
    }()

    /// detached starts a child no pipe ties to this process, so it outlives the app: stdin and stdout are NUL, and stderr
    /// goes to `errors`, an existing file, or NUL.
    convenience init(detached commandLine: String, errors file: URL?, environment: [String: String], directory: String?) throws {
        try self.init(commandLine: commandLine, input: .file("NUL"), output: .file("NUL"), errors: .file(file?.path ?? "NUL"),
                      environment: environment, directory: directory)
    }

    private init(commandLine: String, input inputEnd: End, output outputEnd: End, errors errorsEnd: End, environment: [String: String]?,
                 directory: String?) throws {
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: nil, bInheritHandle: true)
        var parentEnds: [HANDLE] = [], childEnds: [HANDLE] = []
        defer { childEnds.forEach { CloseHandle($0) } }
        func pipe(childReads: Bool) throws -> HANDLE {
            var read: HANDLE?, write: HANDLE?
            guard CreatePipe(&read, &write, &security, 0), let read, let write else {
                parentEnds.forEach { CloseHandle($0) }
                throw PseudoConsole.Failure.win32("CreatePipe", GetLastError())
            }
            let parent = childReads ? write : read
            SetHandleInformation(parent, DWORD(HANDLE_FLAG_INHERIT), 0)
            parentEnds.append(parent)
            childEnds.append(childReads ? read : write)
            return parent
        }
        func overlappedPipe() throws -> HANDLE {
            let name = "\\\\.\\pipe\\agterm-stderr-\(GetCurrentProcessId())-\(UUID().uuidString)"
            let flags = DWORD(PIPE_ACCESS_INBOUND) | DWORD(FILE_FLAG_OVERLAPPED) | DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE)
            let parent = name.withCString(encodedAs: UTF16.self) {
                CreateNamedPipeW($0, flags, DWORD(PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS),
                                 1, 64 * 1024, 64 * 1024, 0, nil)
            }
            guard let parent, parent != INVALID_HANDLE_VALUE else {
                parentEnds.forEach { CloseHandle($0) }
                throw PseudoConsole.Failure.win32("CreateNamedPipeW", GetLastError())
            }
            let child = name.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), 0, &security, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OVERLAPPED), nil)
            }
            guard let child, child != INVALID_HANDLE_VALUE else {
                let code = GetLastError()
                CloseHandle(parent)
                parentEnds.forEach { CloseHandle($0) }
                throw PseudoConsole.Failure.win32("CreateFileW(stderr pipe)", code)
            }
            parentEnds.append(parent)
            childEnds.append(child)
            return parent
        }
        func open(_ path: String, access: DWORD) throws {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &security, DWORD(OPEN_EXISTING), 0, nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                parentEnds.forEach { CloseHandle($0) }
                throw PseudoConsole.Failure.win32("CreateFileW(\(path))", GetLastError())
            }
            childEnds.append(handle)
        }
        func end(_ end: End, childReads: Bool) throws -> HANDLE? {
            switch end {
            case .pipe: return try pipe(childReads: childReads)
            case .overlappedPipe: return try overlappedPipe()
            case .file(let path):
                try open(path, access: childReads ? DWORD(GENERIC_READ) : DWORD(GENERIC_WRITE))
                return nil
            }
        }
        let input = try end(inputEnd, childReads: true)
        let output = try end(outputEnd, childReads: false)
        let errors = try end(errorsEnd, childReads: false)

        // only these handles reach the child, so a pipe spawned on another thread never keeps this one's open
        var inherited = childEnds
        var listSize: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &listSize)
        let list = UnsafeMutableRawPointer.allocate(byteCount: Int(listSize), alignment: 16)
        defer { list.deallocate() }
        let attributes: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(list)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &listSize) else {
            parentEnds.forEach { CloseHandle($0) }
            throw PseudoConsole.Failure.win32("InitializeProcThreadAttributeList", GetLastError())
        }
        defer { DeleteProcThreadAttributeList(attributes) }

        var info = PROCESS_INFORMATION()
        var line = Array(commandLine.utf16) + [0]
        var block = environment.map(PseudoConsole.environmentBlock) ?? []
        let folder = directory.map { Array($0.utf16) + [0] } ?? []
        let flags = DWORD(EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW) | (block.isEmpty ? 0 : DWORD(CREATE_UNICODE_ENVIRONMENT))
        let started = inherited.withUnsafeMutableBufferPointer { handles in
            guard UpdateProcThreadAttribute(attributes, 0, Self.handleListAttribute, handles.baseAddress,
                                            SIZE_T(handles.count * MemoryLayout<HANDLE>.size), nil, nil) else { return false }
            var startup = STARTUPINFOEXW()
            startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
            startup.StartupInfo.dwFlags = DWORD(STARTF_USESTDHANDLES)
            startup.StartupInfo.hStdInput = childEnds[0]
            startup.StartupInfo.hStdOutput = childEnds[1]
            startup.StartupInfo.hStdError = childEnds[2]
            startup.lpAttributeList = attributes
            return withUnsafeMutablePointer(to: &startup) { pointer in
                pointer.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { startupInfo in
                    block.withUnsafeMutableBufferPointer { variables in
                        folder.withUnsafeBufferPointer { directory in
                            CreateProcessW(nil, &line, nil, nil, true, flags, variables.isEmpty ? nil : UnsafeMutableRawPointer(variables.baseAddress),
                                           directory.isEmpty ? nil : directory.baseAddress, startupInfo, &info)
                        }
                    }
                }
            }
        }
        guard started else {
            let code = GetLastError()
            parentEnds.forEach { CloseHandle($0) }
            throw PseudoConsole.Failure.win32("CreateProcessW(\(commandLine))", code)
        }
        PerfCounters.childStarted(commandLine)
        CloseHandle(info.hThread)
        process = info.hProcess
        self.input = input
        self.output = output
        self.errors = errors
        if case .overlappedPipe = errorsEnd { errorsOverlapped = true } else { errorsOverlapped = false }
    }

    deinit {
        closeInput()
        if let output { CloseHandle(output) }
        if let errors { CloseHandle(errors) }
        CloseHandle(process)
    }

    /// read returns the next chunk of stdout, empty once the child's end is closed.
    func read() -> Data {
        output.map(Self.read) ?? Data()
    }

    func readToEnd() -> Data {
        output.map(Self.readToEnd) ?? Data()
    }

    /// readErrors returns the next chunk of stderr, empty once the child's end is closed or stderr is not captured.
    func readErrors() -> Data {
        guard let errors else { return Data() }
        return errorsOverlapped ? Self.readOverlapped(errors) : Self.read(errors)
    }

    func readErrorsToEnd() -> Data {
        var data = Data()
        while true {
            let chunk = readErrors()
            if chunk.isEmpty { return data }
            data.append(chunk)
        }
    }

    func write(_ data: Data) {
        guard let input else { return }
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                var written: DWORD = 0
                guard WriteFile(input, raw.baseAddress! + offset, DWORD(raw.count - offset), &written, nil), written > 0 else { return }
                offset += Int(written)
            }
        }
    }

    func closeInput() {
        if let input { CloseHandle(input) }
        input = nil
    }

    var processID: Int32 {
        Int32(bitPattern: GetProcessId(process))
    }

    var isRunning: Bool {
        WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
    }

    func waitUntilExit() {
        WaitForSingleObject(process, INFINITE)
    }

    /// waitUntilExit(timeout:) answers whether the child exited within `seconds`.
    func waitUntilExit(timeout seconds: Double) -> Bool {
        WaitForSingleObject(process, DWORD(max(0, seconds) * 1000)) == WAIT_OBJECT_0
    }

    var terminationStatus: Int32 {
        var code: DWORD = 0
        GetExitCodeProcess(process, &code)
        return Int32(bitPattern: code)
    }

    func terminate() {
        TerminateProcess(process, 1)
    }

    /// Held is a handle to each process of a set, taken at once, so a later check asks about those very processes and
    /// never one that reused a pid since.
    final class Held: @unchecked Sendable {
        private var handles: [UInt32: HANDLE] = [:]

        init(_ pids: Set<UInt32>) {
            for pid in pids {
                if let handle = OpenProcess(DWORD(SYNCHRONIZE) | DWORD(PROCESS_TERMINATE), false, pid) { handles[pid] = handle }
            }
        }

        deinit { handles.values.forEach { CloseHandle($0) } }

        /// running are the held processes that have not exited.
        var running: Set<UInt32> {
            Set(handles.filter { WaitForSingleObject($0.value, 0) == DWORD(WAIT_TIMEOUT) }.keys)
        }

        /// end terminates `processes` (from `SshLoginEnd.hung`: a held ssh and what runs under it), deepest first: a held
        /// one through its own handle, one under it by pid, which its live parent keeps from being reused. A wrapper
        /// above them is left to see its ssh exit, as it would after ssh gave up by itself.
        func end(_ processes: [WindowsRestore.Process]) {
            for member in processes.reversed() {
                if let handle = handles[member.pid] {
                    TerminateProcess(handle, 1)
                } else if let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, member.pid) {
                    TerminateProcess(handle, 1)
                    CloseHandle(handle)
                }
            }
        }
    }

    private static func read(_ handle: HANDLE) -> Data {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var count: DWORD = 0
        guard ReadFile(handle, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { return Data() }
        return Data(buffer[0..<Int(count)])
    }

    /// readOverlapped reads an overlapped handle as `read` reads a plain one: it waits for the chunk, empty at the end.
    /// The buffer and the OVERLAPPED stay at one address until the read completes, so they are allocated, not inout.
    private static func readOverlapped(_ handle: HANDLE) -> Data {
        let size = 64 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buffer.deallocate() }
        let overlapped = UnsafeMutablePointer<OVERLAPPED>.allocate(capacity: 1)
        defer { overlapped.deallocate() }
        overlapped.initialize(to: OVERLAPPED())
        guard let event = CreateEventW(nil, true, false, nil) else { return Data() }
        defer { CloseHandle(event) }
        overlapped.pointee.hEvent = event
        if !ReadFile(handle, buffer, DWORD(size), nil, overlapped), GetLastError() != DWORD(ERROR_IO_PENDING) { return Data() }
        var count: DWORD = 0
        guard GetOverlappedResult(handle, overlapped, &count, true), count > 0 else { return Data() }
        return Data(bytes: buffer, count: Int(count))
    }

    private static func readToEnd(_ handle: HANDLE) -> Data {
        var data = Data()
        while true {
            let chunk = read(handle)
            if chunk.isEmpty { return data }
            data.append(chunk)
        }
    }
}
