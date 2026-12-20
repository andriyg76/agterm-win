import Foundation

/// WindowsDaemonShell reads a zmx-win daemon's shell from the Windows process table, the Windows half of a Mac's
/// `ZmxDaemonLeader`: a console has no controlling terminal or session leader, but a zmx-win daemon starts exactly two
/// processes, the console host of its pseudo console and the shell `zmx list` reports as the session's `pid`.
public enum WindowsDaemonShell {
    /// consoleHosts run beside a pseudo console's program and are never its shell.
    static let consoleHosts: Set<String> = ["conhost.exe", "openconsole.exe"]

    /// shell is `daemon`'s shell in `table`, nil when the table does not name exactly one. `table` needs the rows of the
    /// daemon and its children, each with its start; a start of 0 is one that could not be read. Windows keeps a dead
    /// parent's pid on its children, so a child that started before the daemon belongs to an earlier holder of its pid,
    /// and a child whose start is unknown leaves the answer unknown.
    public static func shell(ofDaemon daemon: Int32, in table: [ProcessRecord]) -> DaemonShell? {
        guard let row = table.first(where: { $0.pid == daemon }), row.started > 0 else { return nil }
        let children = table.filter { record in
            record.parent == daemon && record.pid != daemon && !consoleHosts.contains(record.executable.lowercased())
                && (record.started == 0 || record.started >= row.started)
        }
        guard children.count == 1, let shell = children.first, shell.started > 0 else { return nil }
        return DaemonShell(pid: shell.pid, started: shell.started)
    }

    /// started is a process creation `FILETIME`, 100 ns ticks since 1601, as microseconds since the epoch: the unit
    /// agterm-server's Windows process table records, so the app and the server name a shell alike.
    public static func started(fileTimeTicks ticks: Int64) -> Int64 {
        ticks / 10 - 11_644_473_600 * 1_000_000
    }
}
