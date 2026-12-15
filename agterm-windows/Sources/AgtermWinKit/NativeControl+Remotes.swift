import Foundation
import agtermCore

extension NativeControl {
    /// remoteList is `remote.list` on agterm-win: every `remotes.conf` record in file order, by the name `session new
    /// --remote` and `window remote open` take, with `self` on an ssh record that reaches this PC's own sshd
    /// (umputun/agterm#1231). A WSL, docker or command record never is this PC's sshd.
    nonisolated public static func remoteList(_ commands: RemoteCommands, selfNames: Set<String>) -> ControlRemoteList {
        ControlRemoteList(entries: commands.entries.map {
            ControlRemoteEntry(destination: $0.name, label: $0.name, isSelf: selfNames.contains($0.name))
        })
    }

    /// sshTargets maps each ssh record's name to the destination ssh connects to, the one `RemoteSelf` judges.
    nonisolated public static func sshTargets(_ commands: RemoteCommands) -> [String: String] {
        var targets: [String: String] = [:]
        for entry in commands.entries {
            guard let record = entry.record, record.kind == .ssh, !record.target.isEmpty else { continue }
            targets[entry.name] = record.target
        }
        return targets
    }

    /// selfRemoteNames is the names of the records that are this PC. It runs ssh and resolves names for up to 5 s, so
    /// callers run it off the main actor.
    nonisolated public static func selfRemoteNames(_ commands: RemoteCommands) -> Set<String> {
        let targets = sshTargets(commands)
        guard !targets.isEmpty else { return [] }
        let found = RemoteSelf.selfDestinations(Array(Set(targets.values)))
        return Set(targets.filter { found.contains($0.value) }.keys)
    }

    static func listRemotes(_ request: ControlRequest) async -> ControlResponse {
        if request.target != nil || request.args?.window != nil { return failure("remote.list takes no target or --window") }
        let commands = RemoteCommands.current
        let selfNames = await Task.detached { selfRemoteNames(commands) }.value
        return ControlResponse(ok: true, result: ControlResult(remotes: remoteList(commands, selfNames: selfNames)))
    }
}
