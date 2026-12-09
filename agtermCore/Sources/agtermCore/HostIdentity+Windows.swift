#if os(Windows)
import Foundation
import WinSDK

extension HostIdentity {
    /// runWindows is `runBounded` on Windows. Foundation's `Process` leaves an empty argument unquoted, so it vanishes
    /// from the command line and `ssh-keygen -N "" -C ""` read `-C` as the passphrase; `WindowsCommandLine` keeps it.
    /// Stdout goes to a temporary file, stdin and stderr to NUL, and the child gets no console of its own.
    static func runWindows(_ program: String, _ arguments: [String]) -> Output? {
        let outputFile = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outputFile) }
        var security = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                           lpSecurityDescriptor: nil, bInheritHandle: true)
        let stdout = outputFile.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ), &security, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_TEMPORARY), nil)
        }
        guard let stdout, stdout != INVALID_HANDLE_VALUE else { return nil }
        var stdoutOpen = true
        defer { if stdoutOpen { CloseHandle(stdout) } }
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
        startup.hStdError = null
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
        let data = (try? Data(contentsOf: outputFile)) ?? Data()
        return Output(status: Int32(bitPattern: code), stdout: data)
    }
}
#endif
