import Foundation
import agtermCore

/// ServerRestore is what restarting a session ended by a lost daemon brings back: each pane's foreground program,
/// captured while the daemon ran, or its pin or creation command, chosen by `CommandRestore.restorePlan`.
/// `.claude/rules/control-api.md` owns the contract.
enum ServerRestore {
    /// Capture is what one read of a pane records.
    enum Capture: Equatable {
        /// keep leaves the previous capture: the read failed, or zmx still holds the pane's creation.
        case keep
        /// none clears it: a shell holds the pane.
        case none
        case program([String])
    }

    /// capture classifies one observation. The daemon's own shell running its launch script is the server's wrapper,
    /// not a program, and replaying it would nest shells, as `RestartReplay.resolve` refuses it.
    static func capture(_ observation: RestartReplay.Observation, shell: String) -> Capture {
        guard let foreground = observation.foreground else { return .keep }
        guard let argv = foreground.command, let program = argv.first else { return .none }
        if observation.isDaemonLeader, CommandRestore.isKnownShell(CommandRestore.basename(program), extra: shell) { return .none }
        return .program(argv)
    }

    /// program is what a restarted pane runs: the pin typed into a login shell, else the capture replayed before
    /// one, else the creation command as it was created. A capture the denylist or the replay rules refuse still
    /// preempts the creation command, as on a Mac, and leaves a plain shell.
    static func program(pin: String?, captured: [String]?, initial: String?, wait: Bool, shell: String,
                        denylist: Set<String>) -> ServerShell.Program {
        let replay = captured.flatMap { argv -> [String]? in
            guard CommandRestore.shouldRestore(argv: argv, denylist: denylist, receivingShell: shell),
                  CommandRestore.shellQuotedLine(argv).utf8.count <= ControlSessionRestartOptions.maxCommandBytes else { return nil }
            return argv
        }
        let plan = CommandRestore.restorePlan(CommandRestore.RestoreInputs(
            wasRestored: true, restoreEnabled: true, hadForeground: captured != nil, foregroundInput: replay.map(CommandRestore.shellQuotedLine),
            initialCommand: initial, restoreOverride: pin, requestedWait: wait))
        if let command = plan.command { return .command(command, wait: plan.waitAfterCommand) }
        guard plan.initialInput != nil else { return .loginShell }
        if let pin { return .returning(pin) }
        return replay.map { .replay($0) } ?? .loginShell
    }

    @MainActor
    static func program(for session: Session, pane: StatusPane, shell: String, denylist: Set<String>) -> ServerShell.Program {
        pane == .right
            ? program(pin: session.splitRestoreCommand, captured: session.splitForegroundCommand, initial: session.splitInitialCommand,
                      wait: session.splitCommandWait, shell: shell, denylist: denylist)
            : program(pin: session.restoreCommand, captured: session.foregroundCommand, initial: session.initialCommand,
                      wait: session.commandWait, shell: shell, denylist: denylist)
    }

    /// captureAll reads every live primary and split pane of `store` through its daemon's shell pid in `leaders` and
    /// answers how many panes hold a program and whether any capture changed. A pane being restarted is skipped.
    @MainActor
    static func captureAll(store: AppStore, panes: ServerPanes, leaders: [String: Int32],
                           observe: (_ leader: Int32, _ shell: String?) -> RestartReplay.Observation) -> (programs: Int, changed: Bool) {
        let shell = (panes.shellPath as NSString).lastPathComponent
        var programs = 0, changed = false
        for session in store.workspaces.flatMap(\.sessions) where !session.ended && session.content == .terminal {
            // no key paths: a write through one called a null pointer in the Windows release build (--static-swift-stdlib)
            var targets: [(UUID, split: Bool)] = [(session.paneIdentity, false)]
            if session.hasSplit, let split = session.splitPaneIdentity { targets.append((split, true)) }
            for (identity, split) in targets where session.daemonBackedPanes.contains(identity) && !panes.isRestarting(identity) {
                guard let leader = leaders[panes.zmxName(for: identity)] else { continue }
                let current = split ? session.splitForegroundCommand : session.foregroundCommand
                let value: [String]?
                switch capture(observe(leader, shell), shell: shell) {
                case .keep: value = current
                case .none: value = nil
                case .program(let argv): value = argv
                }
                if value != nil { programs += 1 }
                if current != value {
                    if split { session.splitForegroundCommand = value } else { session.foregroundCommand = value }
                    changed = true
                }
            }
        }
        return (programs, changed)
    }

    /// adoptCaptures puts back the captures a saved catalog carries, which `AppStore.restore(from:)` leaves for a Mac's
    /// launch to arm: the server keeps them across its own restarts, since its daemons usually outlive it.
    @MainActor
    static func adoptCaptures(_ snapshot: Snapshot, into store: AppStore) {
        for saved in snapshot.workspaces.flatMap(\.sessions) {
            guard let session = store.session(withID: saved.id) else { continue }
            session.foregroundCommand = saved.foregroundCommand
            if session.hasSplit { session.splitForegroundCommand = saved.splitForegroundCommand }
        }
    }
}
