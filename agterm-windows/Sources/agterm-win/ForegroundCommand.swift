import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// ForegroundCommand reads what a pane runs for Re-run commands: the newest child of its shell in a process snapshot,
/// and that process's command line split as the C runtime splits it.
enum ForegroundCommand {
    static func snapshot() -> [WindowsRestore.Process] {
        var processes: [WindowsRestore.Process] = []
        withUnsafeMutablePointer(to: &processes) { pointer in
            nt_process_snapshot({ context, pid, parent, executable in
                let processes = context!.assumingMemoryBound(to: [WindowsRestore.Process].self)
                processes.pointee.append(.init(pid: pid, parent: parent, executable: executable.map { String(decodingCString: $0, as: UTF16.self) } ?? ""))
            }, pointer)
        }
        return processes
    }

    /// command is the argv a pane whose shell is `shell` saves, nil while the shell is at its prompt.
    static func command(shell: UInt32, in snapshot: [WindowsRestore.Process]) -> [String]? {
        guard let pid = WindowsRestore.foreground(of: shell, in: snapshot), let line = commandLine(of: pid), let argv = split(line) else { return nil }
        return WindowsRestore.capture(argv)
    }

    private static func commandLine(of pid: UInt32) -> String? {
        let length = nt_process_command_line(pid, nil, 0)
        guard length > 0 else { return nil }
        var buffer = [UInt16](repeating: 0, count: Int(length))
        guard nt_process_command_line(pid, &buffer, length) == length else { return nil }
        return String(decoding: buffer, as: UTF16.self)
    }

    private static func split(_ line: String) -> [String]? {
        var count: Int32 = 0
        guard let argv = line.withCString(encodedAs: UTF16.self, { CommandLineToArgvW($0, &count) }) else { return nil }
        defer { LocalFree(argv) }
        return (0..<Int(count)).compactMap { argv[$0].map { String(decodingCString: $0, as: UTF16.self) } }
    }
}
