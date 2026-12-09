#if os(Windows)
import WinSDK

/// ParentWatch answers `AgentQuestionRunner.Environment.parent` on Windows, where a dead parent's pid stays this
/// process's parent: the pid while the process that started this one runs, -1 once it ended, so a hook Claude killed
/// (Esc in its terminal) ends the question as the POSIX parent change does.
final class ParentWatch: @unchecked Sendable {
    private let pid: Int32
    private let handle: HANDLE?

    init() {
        var parent: DWORD = 0
        let current = GetCurrentProcessId()
        if let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE {
            var entry = PROCESSENTRY32W()
            entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
            var more = Process32FirstW(snapshot, &entry)
            while more {
                if entry.th32ProcessID == current {
                    parent = entry.th32ParentProcessID
                    break
                }
                more = Process32NextW(snapshot, &entry)
            }
            CloseHandle(snapshot)
        }
        pid = Int32(bitPattern: parent)
        handle = parent == 0 ? nil : OpenProcess(DWORD(SYNCHRONIZE), false, parent)
    }

    deinit { if let handle { CloseHandle(handle) } }

    func current() -> Int32 {
        guard let handle else { return pid }
        return WaitForSingleObject(handle, 0) == WAIT_TIMEOUT ? pid : -1
    }
}
#endif
