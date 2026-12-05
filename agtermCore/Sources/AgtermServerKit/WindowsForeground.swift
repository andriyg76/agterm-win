#if os(Windows)
import Foundation
import WinSDK
import agtermCore

/// WindowsForeground reads what a pane runs on Windows, which has no `/proc` or controlling terminal: the shell's job
/// (`ProcessSweep.childJob`), or the shell itself at its prompt, reported by image name so `CommandRestore` sees an
/// idle shell. Its working directory and PATH would take reading the process's memory, so a replay has neither.
enum WindowsForeground {
    static func argv(leader: Int32) -> [String]? {
        guard let table = ProcProcessTable().snapshot() else { return nil }
        guard let child = ProcessSweep.childJob(of: leader, in: table).first else {
            return table.first { $0.pid == leader }.map { [$0.executable] }
        }
        return commandLine(of: child.pid).map(WindowsCommandLine.split)
    }

    static func observation(leader: Int32, shell: String?) -> RestartReplay.Observation {
        guard let table = ProcProcessTable().snapshot() else {
            return RestartReplay.Observation(foreground: nil, isDaemonLeader: false, workingDirectory: nil)
        }
        let child = ProcessSweep.childJob(of: leader, in: table).first
        let argv = child.map { commandLine(of: $0.pid).map(WindowsCommandLine.split) } ?? table.first { $0.pid == leader }.map { [$0.executable] }
        return RestartReplay.Observation(foreground: argv.flatMap { CommandRestore.paneForeground(argv: $0, extra: shell) },
                                         isDaemonLeader: child == nil, workingDirectory: nil)
    }

    private typealias QueryInformation = @convention(c) (HANDLE?, Int32, UnsafeMutableRawPointer?, ULONG,
                                                         UnsafeMutablePointer<ULONG>?) -> LONG

    /// query is ntdll's NtQueryInformationProcess, found at run time since the SDK ships no import library for it here.
    private static let query: QueryInformation? = {
        guard let ntdll = "ntdll.dll".withCString(encodedAs: UTF16.self, { GetModuleHandleW($0) }),
              let address = GetProcAddress(ntdll, "NtQueryInformationProcess") else { return nil }
        return unsafeBitCast(address, to: QueryInformation.self)
    }()

    /// commandLine is ProcessCommandLineInformation (60, Windows 8.1 and later): a UNICODE_STRING and its text.
    static func commandLine(of pid: Int32) -> String? {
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
