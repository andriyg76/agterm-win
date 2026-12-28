import Foundation
import agtermCore

/// SshErrorPipe decides which children get their stderr on an overlapped named pipe instead of an anonymous one.
/// Windows OpenSSH (9.5p2) that has written its fatal lines to an anonymous-pipe stderr does not exit: a refused host
/// key, a cancelled login or a failed password left ssh.exe and its conhost running until killed. On a named pipe whose
/// child end is overlapped it exits at once (#588). Other console programs keep the anonymous pipe they expect.
public enum SshErrorPipe {
    /// applies to a command line whose program is ssh, bare or with a path, with or without `.exe`.
    public static func applies(to commandLine: String) -> Bool {
        WindowsCommandLine.split(commandLine).first.map(isSsh) ?? false
    }

    /// isSsh answers whether a command-line word names ssh, bare or with a path, with or without `.exe`.
    static func isSsh(_ word: String) -> Bool {
        let name = word.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? word
        return ["ssh", "ssh.exe"].contains(name.lowercased())
    }
}

/// SshLoginEnd is the backstop for an ssh agterm did not start itself (a `remotes.conf` line that runs it through
/// another program), whose stderr is still an anonymous pipe: when the login never completed (no line of our own
/// protocol came on stdout) and a fatal line comes on stderr, each Windows ssh.exe running in the child's tree as that
/// line comes is ended a grace later if it still runs. The text alone never decides: output that came first means the
/// login worked, a tree with no ssh.exe in it (a docker container named ssh, say) is never ended, and an ssh a wrapper
/// starts afterwards to retry is not one of those that can have written the line.
public enum SshLoginEnd {
    /// tree is `root` and every process under it in `snapshot`, children after their parents. A reused pid cannot make
    /// it loop, as each process is taken once, nor reach above `root`: what its parent links lead up to is never in it.
    public static func tree(of root: UInt32, in snapshot: [WindowsRestore.Process]) -> [WindowsRestore.Process] {
        guard let top = snapshot.first(where: { $0.pid == root }) else { return [] }
        var taken: Set<UInt32> = [root], up = top.parent
        while let parent = snapshot.first(where: { $0.pid == up }), !taken.contains(parent.pid) {
            taken.insert(parent.pid)
            up = parent.parent
        }
        var tree = [top], index = 0
        while index < tree.count {
            let parent = tree[index].pid
            for child in snapshot where child.parent == parent && !taken.contains(child.pid) {
                taken.insert(child.pid)
                tree.append(child)
            }
            index += 1
        }
        return tree
    }

    /// sshes are the Windows ssh.exe processes in `tree` as a fatal line comes: the ones that can have written it.
    public static func sshes(in tree: [WindowsRestore.Process]) -> Set<UInt32> {
        Set(tree.filter { SshErrorPipe.isSsh($0.executable) }.map(\.pid))
    }

    /// failed is the one ssh a fatal line can be laid to: the only ssh.exe running as it came. With several (a wrapper
    /// running connections side by side, a ProxyJump's inner ssh) a shared stderr cannot say which wrote it, so none is
    /// ended: Stop and the connect deadline still are.
    public static func failed(in tree: [WindowsRestore.Process]) -> Set<UInt32> {
        let found = sshes(in: tree)
        return found.count == 1 ? found : []
    }

    /// hung is what to end once the grace has passed: each ssh of `running`, those taken as the fatal line came whose
    /// held handle shows them still running (so a pid Windows reused meanwhile is never one), with what runs under it.
    /// An ssh a wrapper started since, to retry, is never among them.
    public static func hung(_ running: Set<UInt32>, in snapshot: [WindowsRestore.Process]) -> [WindowsRestore.Process] {
        running.sorted().flatMap { tree(of: $0, in: snapshot) }
    }

    /// isProtocol answers whether a stdout line is one of our own frames (agtermCore's JSON lines), the sign the login
    /// completed; a banner a wrapper or a remote shell prints first is not.
    public static func isProtocol(_ line: Data) -> Bool {
        line.first { $0 != 0x20 && $0 != 0x09 } == UInt8(ascii: "{")
    }

    /// grace is how long ssh may still take to exit by itself after its fatal line.
    public static let grace = 2.0

    /// fatal are lines in OpenSSH's own wording that it writes only as it gives up, never while a login goes on; a
    /// wrapper's generic text ("Connection refused" alone) is not among them, so it never reads as ssh's.
    static let fatal = ["Host key verification failed.", "Permission denied (", "Too many authentication failures",
                        "kex_exchange_identification: ", "ssh: connect to host ", "ssh: Could not resolve hostname "]

    /// ends answers whether `lines`, the stderr lines that just came, hold a fatal line while no protocol output has
    /// come. Only new lines are read, so an earlier attempt's line never counts against a wrapper's retry.
    public static func ends(lines: [String], sawOutput: Bool) -> Bool {
        guard !sawOutput else { return false }
        return lines.contains { line in fatal.contains { line.contains($0) } }
    }

    /// reason is ssh's own reason for a login that ended, its fatal lines from `stderr` in order, or nil when ssh wrote
    /// none: a failed ssh login is told in ssh's words, not as a WSL distribution or a Windows host that does not answer.
    public static func reason(_ stderr: String) -> String? {
        let lines = stderr.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in fatal.contains { line.contains($0) } }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Lines splits stderr as it comes into whole lines, keeping a partial last line for the next chunk.
    public struct Lines: Sendable {
        private var partial = ""
        public init() {}

        public mutating func take(_ text: String) -> [String] {
            var lines = (partial + text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            partial = lines.removeLast()
            // a partial line past 4 KB is read as it stands, so a stderr with no newline never grows without bound
            if partial.count > 4096 { lines.append(partial); partial = "" }
            return lines
        }
    }
}
