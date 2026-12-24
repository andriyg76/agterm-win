import Foundation
import agtermCore

/// WindowsRestore is Re-run commands' Windows half of macOS `ForegroundProcess`: which process a pane's foreground is,
/// and what of its argv is saved and replayed. A console has no foreground process group, so the foreground is the
/// program the pane's shell started, which a Mac reads as the group's leader.
public enum WindowsRestore {
    /// Process is one Toolhelp snapshot entry.
    public struct Process: Equatable, Sendable {
        public let pid: UInt32
        public let parent: UInt32
        public let executable: String

        public init(pid: UInt32, parent: UInt32, executable: String) {
            self.pid = pid
            self.parent = parent
            self.executable = executable
        }
    }

    /// consoleHosts run beside a console program and are never what the pane shows.
    static let consoleHosts: Set<String> = ["conhost", "openconsole"]

    /// shells at their prompt are not a command to re-run.
    static let shells: Set<String> = ["cmd", "powershell", "pwsh", "bash", "sh", "zsh", "fish", "nu", "wsl"]

    public static func isShell(_ path: String) -> Bool { shells.contains(name(path)) }

    /// foreground is the newest child of `shell`, nil when the shell runs nothing. It is the command typed at the prompt,
    /// not what that command started: `git log` replays as itself rather than as the `less` it pages through. A child of
    /// the shell's own name is a launcher's real shell (Git Bash's `bin\bash.exe` starts `usr\bin\bash.exe`), so the
    /// walk goes through it. A snapshot lists processes in creation order, so the last child is the newest.
    public static func foreground(of shell: UInt32, in snapshot: [Process]) -> UInt32? {
        let shellName = snapshot.first { $0.pid == shell }.map { name($0.executable) }
        var current = shell
        // a bound, since a reused pid can make the parent links cycle
        for _ in 0..<8 {
            guard let child = snapshot.last(where: { $0.parent == current && $0.pid != current && !consoleHosts.contains(name($0.executable)) })
            else { return nil }
            guard name(child.executable) == shellName else { return child.pid }
            current = child.pid
        }
        return nil
    }

    /// name is a program as a denylist entry spells it: no folder, no `.exe`, lower case.
    public static func name(_ path: String) -> String {
        let last = (path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path).lowercased()
        return last.hasSuffix(".exe") ? String(last.dropLast(4)) : last
    }

    /// capture is what a pane saves from its foreground argv: nil for a shell at its prompt, as `CommandRestore.isIdleShell`
    /// reads one on a Mac, with Windows' `/`-switches counted as flags.
    public static func capture(_ argv: [String]) -> [String]? {
        guard let first = argv.first, !first.isEmpty else { return nil }
        if shells.contains(name(first)), argv.dropFirst().allSatisfy({ $0.hasPrefix("-") || $0.hasPrefix("/") }) { return nil }
        return argv
    }

    /// shouldRestore is `CommandRestore.shouldRestore` with argv[0] as `name` spells it, so `vim` in the denylist matches
    /// `C:\Program Files\Vim\vim91\vim.exe`.
    public static func shouldRestore(_ argv: [String], denylist: Set<String>) -> Bool {
        guard let first = argv.first else { return false }
        return CommandRestore.shouldRestore(argv: [name(first)] + argv.dropFirst(), denylist: denylist)
    }

    /// paneRun is what a restored pane starts with: a `session.restore` pin wins over the capture, `""` meaning a plain
    /// shell, and the denylist judges only the capture, as `CommandRestore` does on a Mac.
    /// directoryIsGone says a pane's saved Windows folder no longer exists, so its captured command is not replayed
    /// (umputun/agterm#1223). A WSL or remote path is not one this PC can check and is never gone.
    public static func directoryIsGone(_ path: String, exists: (String) -> Bool = directoryExists) -> Bool {
        let utf8 = Array(path.utf8)
        let drive = utf8.count >= 3 && (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(utf8[0] & 0xDF)
            && utf8[1] == UInt8(ascii: ":") && (utf8[2] == UInt8(ascii: "\\") || utf8[2] == UInt8(ascii: "/"))
        let unc = path.hasPrefix("\\\\") && !path.hasPrefix("\\\\wsl")
        guard drive || unc else { return false }
        return !exists(path)
    }

    public static func directoryExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public static func paneRun(pin: String?, capture: [String]?, denylist: Set<String>) -> PaneRun? {
        if let pin { return pin.isEmpty ? nil : .line(pin) }
        guard let capture, shouldRestore(capture, denylist: denylist) else { return nil }
        return .replay(capture)
    }
}

/// PaneRun is a program a pane's shell starts with and returns to its prompt from: a captured argv or a pinned line.
public enum PaneRun: Equatable, Sendable {
    case replay([String])
    case line(String)
}
