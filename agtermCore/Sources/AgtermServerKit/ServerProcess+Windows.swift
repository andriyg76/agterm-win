#if os(Windows)
import Foundation
import WinSDK
import agtermCore

extension ServerProcess {
    /// run starts the child with CREATE_NO_WINDOW. The server has no console, so Foundation's `Process` gave every zmx call
    /// a console of its own, which the default terminal showed as a window taking the foreground once a second.
    /// A descendant holding an output pipe is bounded by `grace`, as on Linux: its reader is given up, not joined.
    static func run(_ argv: [String], environment: [String: String], directory: String? = nil, input: Data? = nil,
                    timeout: TimeInterval) throws -> Output {
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: nil, bInheritHandle: true)
        var parentEnds: [HANDLE] = []
        var childEnds: [HANDLE] = []
        defer { childEnds.forEach { CloseHandle($0) } }
        func failed(_ call: String) -> Failure {
            let code = GetLastError()
            parentEnds.forEach { CloseHandle($0) }
            return Failure.launch("\(argv[0]): \(call) failed: Win32 error \(code)")
        }
        func pipe(childReads: Bool) throws -> HANDLE {
            var read: HANDLE?, write: HANDLE?
            guard CreatePipe(&read, &write, &security, 0), let read, let write else { throw failed("CreatePipe") }
            let parent = childReads ? write : read
            SetHandleInformation(parent, DWORD(HANDLE_FLAG_INHERIT), 0)
            parentEnds.append(parent)
            childEnds.append(childReads ? read : write)
            return parent
        }
        let stdin: HANDLE?
        if input != nil {
            stdin = try pipe(childReads: true)
        } else {
            let null = "NUL".withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), &security, DWORD(OPEN_EXISTING), 0, nil)
            }
            guard let null, null != INVALID_HANDLE_VALUE else { throw failed("CreateFileW(NUL)") }
            childEnds.append(null)
            stdin = nil
        }
        let stdout = try pipe(childReads: false)
        let stderr = try pipe(childReads: false)

        // only these handles reach the child, so a pipe another thread is spawning with never stays open in this one
        var inherited = childEnds
        var listSize: SIZE_T = 0
        _ = InitializeProcThreadAttributeList(nil, 1, 0, &listSize)
        let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(listSize), alignment: 16)
        defer { storage.deallocate() }
        let attributes: LPPROC_THREAD_ATTRIBUTE_LIST = OpaquePointer(storage)
        guard InitializeProcThreadAttributeList(attributes, 1, 0, &listSize) else { throw failed("InitializeProcThreadAttributeList") }
        defer { DeleteProcThreadAttributeList(attributes) }

        var info = PROCESS_INFORMATION()
        var line = Array(windowsCommandLine(argv).utf16) + [0]
        let program = Array(argv[0].utf16) + [0]
        var block = environmentBlock(environment)
        let folder = directory.map { Array($0.utf16) + [0] } ?? []
        let flags = DWORD(EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW) | DWORD(CREATE_UNICODE_ENVIRONMENT)
        let started = inherited.withUnsafeMutableBufferPointer { handles in
            // PROC_THREAD_ATTRIBUTE_HANDLE_LIST, a macro the importer does not bring over
            guard UpdateProcThreadAttribute(attributes, 0, DWORD_PTR(0x20002), handles.baseAddress,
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
                            program.withUnsafeBufferPointer { application in
                                CreateProcessW(application.baseAddress, &line, nil, nil, true, flags, UnsafeMutableRawPointer(variables.baseAddress),
                                               directory.isEmpty ? nil : directory.baseAddress, startupInfo, &info)
                            }
                        }
                    }
                }
            }
        }
        guard started, let process = info.hProcess else { throw failed("CreateProcessW") }
        PerfCounters.childStarted(argv[0])
        defer { CloseHandle(process) }
        CloseHandle(info.hThread)
        // the child's ends close here, not at return: a write end this process still holds keeps EOF from the readers
        childEnds.forEach { CloseHandle($0) }
        childEnds = []

        let out = Reader(stdout)
        let err = Reader(stderr)
        if let stdin, let input {
            let feed: @Sendable () -> Void = { [stdin = UInt(bitPattern: stdin)] in
                let handle = HANDLE(bitPattern: stdin)!
                input.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        var written: DWORD = 0
                        guard WriteFile(handle, raw.baseAddress! + offset, DWORD(raw.count - offset), &written, nil), written > 0 else { break }
                        offset += Int(written)
                    }
                }
                CloseHandle(handle)
            }
            Thread(block: feed).start()
        }
        let milliseconds = DWORD(min(max(timeout, 0) * 1000, Double(DWORD.max - 1)))
        guard WaitForSingleObject(process, milliseconds) == DWORD(WAIT_OBJECT_0) else {
            TerminateProcess(process, 1)
            _ = WaitForSingleObject(process, DWORD(grace * 1000))
            throw Failure.timedOut(argv)
        }
        var code: DWORD = 0
        GetExitCodeProcess(process, &code)
        let captured = out.collect(grace)
        return Output(status: Int32(bitPattern: code), stdout: captured.text, stdoutComplete: captured.complete,
                      stderr: err.collect(grace).text)
    }

    /// Reader drains one pipe on its own thread until EOF, then closes it; `collect` waits for it at most `timeout`.
    private final class Reader: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var reachedEnd = false
        private let done = DispatchSemaphore(value: 0)

        init(_ handle: HANDLE) {
            let pipe = UInt(bitPattern: handle)
            let drain: @Sendable () -> Void = { [self] in
                let handle = HANDLE(bitPattern: pipe)!
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    var count: DWORD = 0
                    guard ReadFile(handle, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { break }
                    lock.withLock { data.append(contentsOf: buffer[0..<Int(count)]) }
                }
                CloseHandle(handle)
                lock.withLock { reachedEnd = true }
                done.signal()
            }
            Thread(block: drain).start()
        }

        func collect(_ timeout: TimeInterval) -> (text: String, complete: Bool) {
            _ = done.wait(timeout: .now() + timeout)
            return lock.withLock { (String(decoding: data, as: UTF8.self), reachedEnd) }
        }
    }
}
#endif
