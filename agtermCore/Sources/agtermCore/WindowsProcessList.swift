#if os(Windows)
import Foundation
import WinSDK

/// WindowsProcessList reads the process table without WMI, for agterm-win and the Windows agterm-server alike: a
/// Toolhelp32 snapshot, and a process's command line only when asked.
public enum WindowsProcessList {
    /// snapshot is every process's pid, parent and image name; nil when the snapshot fails.
    public static func snapshot() -> [AgentHookProcess]? {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard let snapshot, snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var records: [AgentHookProcess] = []
        var more = Process32FirstW(snapshot, &entry)
        while more {
            let executable = withUnsafeBytes(of: entry.szExeFile) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
            records.append(AgentHookProcess(pid: Int(entry.th32ProcessID), parent: Int(entry.th32ParentProcessID), executable: executable))
            more = Process32NextW(snapshot, &entry)
        }
        return records
    }

    /// workerRefusal answers an `ask.agent` whose client runs under a worker agent, as `agent.hook` drops a worker's
    /// event: its question stays in its agent, where nobody watching the pane sees it held.
    public static func workerRefusal(_ request: ControlRequest, client fd: Int32) -> ControlResponse? {
        guard request.cmd == .askAgent, let pid = UnixSocket.peerProcess(fd), lineage(from: pid)?.isWorker == true else { return nil }
        return ControlResponse(ok: false, error: "a worker agent's question stays in that agent")
    }

    /// lineage is the agent-hook worker check over a fresh snapshot.
    public static func lineage(from ppid: Int) -> AgentHookLineage? {
        guard let processes = snapshot() else { return nil }
        return AgentHookLineage.walk(from: ppid, processes: processes) { commandLine(of: Int32(truncatingIfNeeded: $0)) }
    }

    private typealias QueryInformation = @convention(c) (HANDLE?, Int32, UnsafeMutableRawPointer?, ULONG,
                                                         UnsafeMutablePointer<ULONG>?) -> LONG

    /// query is ntdll's NtQueryInformationProcess, found at run time since the SDK ships no import library for it here.
    private static let query: QueryInformation? = {
        guard let ntdll = "ntdll.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(ntdll, "NtQueryInformationProcess") else { return nil }
        return unsafeBitCast(address, to: QueryInformation.self)
    }()

    /// parent is this process's parent pid, ProcessBasicInformation's InheritedFromUniqueProcessId, without a snapshot.
    public static func parent() -> Int? {
        guard let query else { return nil }
        var info = [UInt](repeating: 0, count: 6)
        let read = info.withUnsafeMutableBytes { query(GetCurrentProcess(), 0, $0.baseAddress, ULONG($0.count), nil) }
        return read >= 0 && info[5] != 0 ? Int(info[5]) : nil
    }

    /// commandLine is ProcessCommandLineInformation (60, Windows 8.1 and later): a UNICODE_STRING and its text.
    public static func commandLine(of pid: Int32) -> String? {
        guard let query, let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: pid)) else {
            return nil
        }
        defer { CloseHandle(process) }
        var size: ULONG = 0
        _ = query(process, 60, nil, 0, &size)
        guard size >= ULONG(MemoryLayout<UInt>.size * 2) else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<UInt>.alignment)
        defer { buffer.deallocate() }
        guard query(process, 60, buffer, size, &size) >= 0 else { return nil }
        let length = Int(buffer.load(as: UInt16.self)) / 2
        guard let text = buffer.load(fromByteOffset: MemoryLayout<UInt>.size, as: UnsafePointer<UInt16>?.self) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: text, count: length), as: UTF16.self)
    }
}
#endif
