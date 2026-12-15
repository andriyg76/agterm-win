#if os(Windows)
import Foundation
import WinSDK

extension HostIdentity {
    /// runWindows is `runBounded` on Windows. Foundation's `Process` leaves an empty argument unquoted, so it vanishes
    /// from the command line and `ssh-keygen -N "" -C ""` read `-C` as the passphrase; `WindowsCommandLine` keeps it.
    /// Stdout and stderr each go to a temporary file, so neither can fill and stall the child; stdin goes to NUL, and
    /// the child gets no console of its own. Stderr carries sshd's reason when it refuses a config query (#1224).
    static func runWindows(_ program: String, _ arguments: [String]) -> Output? {
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: nil, bInheritHandle: true)
        let outputFile = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-probe-\(UUID().uuidString)")
        let errorFile = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-probe-\(UUID().uuidString).err")
        defer {
            try? FileManager.default.removeItem(at: outputFile)
            try? FileManager.default.removeItem(at: errorFile)
        }
        func create(_ url: URL) -> HANDLE? {
            let handle = url.path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ), &security, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_TEMPORARY), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
            return handle
        }
        guard let stdout = create(outputFile) else { return nil }
        var stdoutOpen = true
        defer { if stdoutOpen { CloseHandle(stdout) } }
        guard let stderr = create(errorFile) else { return nil }
        var stderrOpen = true
        defer { if stderrOpen { CloseHandle(stderr) } }
        let null = "NUL".withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE), &security,
                        DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let null, null != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(null) }

        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        startup.dwFlags = DWORD(STARTF_USESTDHANDLES)
        startup.hStdInput = null
        startup.hStdOutput = stdout
        startup.hStdError = stderr
        var info = PROCESS_INFORMATION()
        var line = Array(([program] + arguments).map(WindowsCommandLine.quoted).joined(separator: " ").utf16) + [0]
        let application = Array(program.utf16) + [0]
        let started = application.withUnsafeBufferPointer {
            CreateProcessW($0.baseAddress, &line, nil, nil, true, DWORD(CREATE_NO_WINDOW), nil, nil, &startup, &info)
        }
        guard started, let process = info.hProcess else { return nil }
        defer { CloseHandle(process) }
        CloseHandle(info.hThread)
        guard WaitForSingleObject(process, 5000) == WAIT_OBJECT_0 else {
            TerminateProcess(process, 1)
            return nil
        }
        var code: DWORD = 1
        GetExitCodeProcess(process, &code)
        CloseHandle(stdout)
        stdoutOpen = false
        CloseHandle(stderr)
        stderrOpen = false
        return Output(status: Int32(bitPattern: code), stdout: (try? Data(contentsOf: outputFile)) ?? Data(),
                      stderr: (try? Data(contentsOf: errorFile)) ?? Data())
    }
}
#endif
