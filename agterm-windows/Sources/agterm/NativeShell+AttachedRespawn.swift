import AgtermWinKit
import Foundation
import agtermCore

/// Carries an attached row's pane across its origin respawning the shell, as a Mac's `ControlServer+Respawn` does: the
/// origin publishes `pane.respawn` once a new shell runs under the daemon, and a pane whose attach exited cleanly attaches
/// again, attach-only, when the origin's count passed the one it last attached to. `RemoteRespawnBook` owns the join.
extension NativeShell {
    /// armAttachedPane records an attached row's first attach of `terminal` and lets the pane attach its origin daemon
    /// again, for a respawn, a takeover and the unowned retry alike.
    func armAttachedPane(_ terminal: NativeTerminal, of id: Foundation.UUID) {
        guard let pane = UUID(uuidString: terminal.paneToken) else { return }
        RemoteRespawnBook.shared.attachStarted(pane: pane, session: id)
        localStore.remotePaneResumed(pane, forSession: id)
        terminal.reattach = { [weak self, weak terminal] lead in
            guard let self, let terminal else { return }
            reattachAttached(terminal, pane: pane, of: id, lead: lead)
        }
    }

    /// applyAttachedRespawns feeds what the origin reported into the book for each local pane of the row; a frame names
    /// one daemon and leaves the others as they were.
    func applyAttachedRespawns(_ respawns: PresentationRespawns, seed: Bool, forSession id: Foundation.UUID) {
        guard let binding = localStore.session(withID: id)?.remotePresentation?.binding else { return }
        for (pane, daemon) in binding.daemonsByPane {
            guard seed || respawns.generations[daemon] != nil else { continue }
            let mark = RemoteRespawnBook.Mark(epoch: respawns.epoch, generation: respawns.generations[daemon] ?? 0)
            if RemoteRespawnBook.shared.observe(mark, pane: pane, session: id, seed: seed) { reconnectAttached(pane, of: id) }
        }
    }

    /// attachedPaneHeld takes an attached pane's clean exit, which is its origin daemon ending: true while the pane stays,
    /// attached again when the origin respawned it, or held until a respawn or the origin removing the pane says which;
    /// false to close it as any ended pane, when the origin removed it or cannot publish a respawn.
    func attachedPaneHeld(_ terminal: NativeTerminal, of id: Foundation.UUID) -> Bool {
        guard localStore.session(withID: id)?.remotePresentation != nil, let pane = UUID(uuidString: terminal.paneToken) else { return false }
        if RemoteRespawnBook.shared.held(pane: pane, session: id) {
            log("native shell: attached [\(id)] pane \(pane) attaches its respawned shell")
            terminal.reattach?(ZmxLeadAttachment(claim: false))
            return true
        }
        guard !localStore.canCloseRemovedRemotePane(pane, forSession: id),
              attachedOriginSupports(id, kind: PresentationHub.restartRespawnKind) == true else { return false }
        localStore.remotePaneHeld(pane, forSession: id)
        // Restart stays offered on a held primary pane, as on any ended one
        if localStore.session(withID: id)?.paneIdentity == pane { localExited(id) }
        return true
    }

    /// closeHeldAttachedPanes closes the held panes among `removed`, the ones the origin no longer lists.
    func closeHeldAttachedPanes(_ removed: [Foundation.UUID], of id: Foundation.UUID) {
        guard let session = local(id) else { return }
        for pane in removed where localStore.remotePaneIsHeld(pane, forSession: id) {
            let terminal = session.stored.paneIdentity == pane ? session.terminal
                : session.stored.splitPaneIdentity == pane ? session.splitTerminal : nil
            if let terminal { closeExitedPane(id, terminal) }
        }
    }

    /// pruneRespawnBook drops the entries of panes no open or soft-closed row, or server row, of any window holds.
    static func pruneRespawnBook() {
        RemoteRespawnBook.shared.prune { pane, session in
            NativeApp.shells.contains { shell in
                guard let row = shell.localStore.session(withID: session) ?? shell.localStore.pendingCloseSession(withID: session)
                    ?? shell.serverRow(session)?.row else { return false }
                return row.paneIdentity == pane || row.splitPaneIdentity == pane
            }
        }
    }

    private func reconnectAttached(_ pane: Foundation.UUID, of id: Foundation.UUID) {
        guard let session = local(id) else { return }
        let terminal = session.stored.paneIdentity == pane ? session.terminal
            : session.stored.splitPaneIdentity == pane ? session.splitTerminal : nil
        terminal?.reattach?(ZmxLeadAttachment(claim: false))
    }

    /// reattachAttached starts a fresh `zmx attach` of the pane's origin daemon in the same terminal; one that cannot be
    /// built leaves the pane as it is.
    private func reattachAttached(_ terminal: NativeTerminal, pane: Foundation.UUID, of id: Foundation.UUID, lead: ZmxLeadAttachment) {
        guard let stored = localStore.session(withID: id), let binding = stored.remotePresentation?.binding,
              let origin = binding.origin, let daemon = binding.daemon(forLocalPane: pane),
              let line = try? RemoteHost(name: origin.host).attachCommandLine(endpoint: origin.endpoint, daemon: daemon, lead: lead) else {
            log(.warn, "native shell: attached [\(id)] pane \(pane) has no origin daemon to attach")
            return
        }
        let role: StatusPane = stored.splitPaneIdentity == pane ? .right : .left
        // the row's directory is the origin's (a Linux host's /home/...), which CreateProcessW refuses when no such folder is here
        var isFolder: ObjCBool = false
        let saved = local(id).flatMap { role == .right ? $0.splitDirectory : $0.directory }
        let directory = saved.flatMap { FileManager.default.fileExists(atPath: $0, isDirectory: &isFolder) && isFolder.boolValue ? $0 : nil }
            ?? ProcessInfo.processInfo.environment["USERPROFILE"]
        ZmxLeadBook.shared.begin(lead, pane: pane, reattaching: true)
        RemoteRespawnBook.shared.attachStarted(pane: pane, session: id)
        localStore.remotePaneResumed(pane, forSession: id)
        if let index = locals.firstIndex(where: { $0.id == id }), role == .left, locals[index].exited {
            locals[index].exited = false
            rebuild()
        }
        terminal.start(line, directory: directory, environment: ShellIntegration.environment(for: line, merging: sessionEnvironment(id, pane: role)))
        syncLeadCover(terminal)
        localStore.leadRoleChanged()
    }

    /// retryGoneAttach attaches a remote pane again when its attach did not get in while the server still lists the pane
    /// (`AttachGoneRetry`), for an attached row and a server window alike; false to end it as before. The attach claims no
    /// lead, so another client that took the new pane keeps it; `end` runs when the server stops listing it meanwhile.
    func retryGoneAttach(_ terminal: NativeTerminal, code: Int, listed: @escaping () -> Bool, end: @escaping () -> Void) -> Bool {
        guard terminal.reattach != nil, let delay = terminal.goneRetry.next(code: code, screen: terminal.exitScreen,
                                                                             reportedLead: terminal.reportedLead, startedAt: terminal.startedAt, listed: listed(),
                                                                             continuing: terminal.goneRetrying) else { return false }
        log("native shell: pane \(terminal.paneToken) found no daemon on its origin yet; it attaches again in \(delay)")
        let starts = terminal.starts
        Task { @MainActor [weak terminal] in
            try? await Task.sleep(for: delay)
            guard let terminal, terminal.starts == starts, !terminal.running else { return }
            guard listed() else { return end() }
            terminal.reattach?(ZmxLeadAttachment(claim: false))
            terminal.goneRetrying = true
        }
        return true
    }
}
