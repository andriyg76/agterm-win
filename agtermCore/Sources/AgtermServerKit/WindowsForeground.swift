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

    static func commandLine(of pid: Int32) -> String? { WindowsProcessList.commandLine(of: pid) }
}
#endif
