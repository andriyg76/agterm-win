import AgtermWinKit
import agtermCore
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

    /// pane is what `tree` reports for a pane whose own process is `shell`: the innermost shell's name at its prompt,
    /// following shells started with only switches, else the program's argv, its executable alone when its command line
    /// cannot be read. A pane started with a program rather than a shell reports that program. Nil when `shell` is not
    /// in the snapshot, and for WSL, whose programs run in its VM where no snapshot sees them.
    static func pane(shell: UInt32, in snapshot: [WindowsRestore.Process]) -> CommandRestore.PaneForeground? {
        guard var current = snapshot.first(where: { $0.pid == shell }), WindowsRestore.name(current.executable) != "wsl" else { return nil }
        guard WindowsRestore.isShell(current.executable) else { return program(current) }
        // a bound, since a reused pid can make the parent links cycle
        for _ in 0..<8 {
            guard let pid = WindowsRestore.foreground(of: current.pid, in: snapshot), let child = snapshot.first(where: { $0.pid == pid }) else {
                return .foregroundShell(WindowsRestore.name(current.executable))
            }
            guard let argv = argv(of: pid), WindowsRestore.capture(argv) == nil else { return program(child) }
            current = child
        }
        return nil
    }

    private static func program(_ process: WindowsRestore.Process) -> CommandRestore.PaneForeground {
        .program(argv(of: process.pid) ?? [process.executable])
    }

    private static func argv(of pid: UInt32) -> [String]? {
        guard let line = commandLine(of: pid), let argv = split(line), !argv.isEmpty else { return nil }
        return argv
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
