#if os(Windows)
import Foundation
import WinSDK
import agtermCore

extension ProcProcessTable {
    /// windowsSnapshot is the Toolhelp32 process list.
    static func windowsSnapshot() -> [ProcessRecord]? {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var records: [ProcessRecord] = []
        var more = Process32FirstW(snapshot, &entry)
        while more {
            let pid = Int32(bitPattern: entry.th32ProcessID)
            let executable = withUnsafeBytes(of: entry.szExeFile) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
            records.append(ProcessRecord(pid: pid, started: Self.started(entry.th32ProcessID), parent: Int32(bitPattern: entry.th32ParentProcessID),
                                         executable: executable))
            more = Process32NextW(snapshot, &entry)
        }
        return records
    }

    /// started is the creation time in microseconds since the epoch, 0 for a process this account cannot open.
    private static func started(_ pid: DWORD) -> Int64 {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return 0 }
        defer { CloseHandle(process) }
        var creation = FILETIME(), exit = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &creation, &exit, &kernel, &user) else { return 0 }
        let ticks = Int64(creation.dwHighDateTime) << 32 | Int64(creation.dwLowDateTime)
        return ticks / 10 - 11_644_473_600 * 1_000_000
    }

    /// terminate ends each process: Windows has no signals, so every ending signal does what a closed console would.
    static func terminate(_ pids: [Int32], signal: Int32) {
        for pid in pids {
            guard let handle = OpenProcess(DWORD(PROCESS_TERMINATE), false, DWORD(bitPattern: pid)) else { continue }
            TerminateProcess(handle, 128 + UINT(signal))
            CloseHandle(handle)
        }
    }
}

extension ProcDaemon {
    /// listedLeaders reads `zmx list`'s `pid=` fields: Windows has no `/proc` to find a daemon's argv and environment in.
    static func listedLeaders(directory: String, executable: String) -> [String: Int32]? {
        var environment = ProcessInfo.processInfo.environment
        environment["ZMX_DIR"] = directory
        environment["ZMX_SESSION"] = ""
        environment["ZMX_SESSION_PREFIX"] = ""
        guard let output = try? ServerProcess.run([executable, "list"], environment: environment, timeout: ProcessZmxRunner.timeout),
              output.status == 0, output.stdoutComplete, let records = try? ZmxListParser.parse(output.stdout) else { return nil }
        return Dictionary(records.compactMap { record in record.leaderPID.map { (record.name, $0) } }) { first, _ in first }
    }
}
#endif
