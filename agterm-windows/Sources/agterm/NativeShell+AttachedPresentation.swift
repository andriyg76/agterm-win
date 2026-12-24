import AgtermWinKit
import Foundation
import agtermCore

/// AttachedPresentations keeps one `zmx present` stream per attached row of a window's local store.
@MainActor
final class AttachedPresentations {
    var clients: [Foundation.UUID: RemotePresentationClient] = [:]
    var ticking: Task<Void, Never>?
}

/// The presentation streams of attached rows, as agterm-linux `syncRemotePresentations` keeps them: each row bound to a
/// `remotes.conf` host reads its origin session's stream through that host's command, the same client a server
/// window's rows use. Program overlays and pages stay on the origin (`WindowsPresentation.attachedKinds`).
extension NativeShell {
    /// syncAttachedPresentations opens a stream for every attached row that has none and ends the streams of rows gone.
    func syncAttachedPresentations() {
        let book = attachedPresentations
        let rows = localStore.workspaces.flatMap(\.sessions).filter {
            $0.remoteHost != nil && $0.remotePresentation?.binding != nil && $0.remotePresentation?.originEnded != true
        }
        let ids = Set(rows.map(\.id))
        for id in Array(book.clients.keys) where !ids.contains(id) { stopAttachedPresentation(id) }
        for row in rows where book.clients[row.id] == nil { startAttachedPresentation(row) }
    }

    /// attachedOriginSupports reads the stream's handshake: "layout" is what every origin able to present sends, so a
    /// stream without it is not up yet.
    func attachedOriginSupports(_ id: Foundation.UUID, kind: String) -> Bool? {
        guard let client = attachedPresentations.clients[id], client.originSupports("layout") else { return nil }
        return client.originSupports(kind)
    }

    func stopAttachedPresentations() {
        for id in Array(attachedPresentations.clients.keys) { stopAttachedPresentation(id) }
    }

    private func startAttachedPresentation(_ session: Session) {
        let id = session.id
        guard let name = session.remoteHost, let binding = session.remotePresentation?.binding else { return }
        let argv: [String]
        do {
            argv = try RemoteSession.presentCommand(host: name, session: binding.remoteSessionID)
        } catch {
            log(.warn, "native shell: no presentation stream for attached [\(id)]: \(error)")
            return
        }
        let client = RemotePresentationClient(argv: argv, presentationVersion: binding.presentationVersion,
                                              transport: RemoteTransport(host: RemoteHost(name: name)),
                                              effects: attachedEffects(for: id), presents: true, kinds: WindowsPresentation.attachedKinds)
        attachedPresentations.clients[id] = client
        // a clear made here reaches the origin, as a server window's does
        localStore.onOriginFrame = { [weak self] id, body in
            MainActor.assumeIsolated {
                guard let client = self?.attachedPresentations.clients[id], client.originSupports(PresentationHub.statusClearKind) else { return false }
                client.answer(body)
                return true
            }
        }
        client.start()
        startAttachedTicking()
        adoptOriginCwdIfHome(session, host: name, origin: binding.remoteSessionID)
    }

    /// adoptOriginCwdIfHome repairs a terminal row that an earlier build saved in this PC's home: it reads the origin's
    /// folder once and takes it until the pane reports its own, as the Mac's relaunch origin check does (#694,
    /// umputun/agterm#1243). A row attached by this build already holds the origin's folder.
    private func adoptOriginCwdIfHome(_ session: Session, host: String, origin: String) {
        guard session.content == .terminal, let home = ProcessInfo.processInfo.environment["USERPROFILE"],
              session.initialCwd == home else { return }
        let id = session.id
        Task { @MainActor [weak self] in
            guard let self, let tree = await remoteTree(host).result?.remote,
                  let listed = tree.sessions.first(where: { $0.id.lowercased() == origin.lowercased() }) else { return }
            localStore.adoptOriginCwd(listed.cwd, forSession: id)
        }
    }

    private func stopAttachedPresentation(_ id: Foundation.UUID) {
        guard let client = attachedPresentations.clients.removeValue(forKey: id) else { return }
        client.stop()
        NativeCompanionFollower.shared.forget(id)
        dismissReplicaAsk(ifShownFor: id)
        clearBridgedHud(id)
        SessionPickBook.shared.dropReplicas(forSession: id)
    }

    /// startAttachedTicking drives the streams' retries and liveness once a second while any is open.
    private func startAttachedTicking() {
        let book = attachedPresentations
        guard book.ticking == nil else { return }
        book.ticking = Task { @MainActor [weak book] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let book, !book.clients.isEmpty else {
                    book?.ticking = nil
                    return
                }
                for client in book.clients.values { client.tick() }
                NativeShell.pruneRespawnBook()
            }
        }
    }

    /// applyAttachedLayout follows the origin's panes as agterm-linux `applyRemoteLayout` does: a split added there
    /// attaches here, and its visibility, axis and order follow. A pane the origin closes ends its attach, which closes
    /// it here as any exited pane. The origin's scratch is left out: an agterm-win row's scratch is its own until the
    /// Windows scratch can attach one, so `session scratch` on the row is refused as upstream refuses it without one.
    private func applyAttachedLayout(_ layout: PresentationLayout, forSession id: Foundation.UUID) {
        var panes = layout
        panes.scratch = nil
        panes.scratchShown = nil
        let removed = localStore.applyRemoteLayout(panes, forSession: id, attach: AttachedPaneLines())
        closeHeldAttachedPanes(removed, of: id)
        log("native shell: layout for attached [\(id)]: \(layout.panes.count) pane(s), shown \(layout.shown)")
        panesChanged(id)
    }

    private func answerAttached(_ id: Foundation.UUID, _ body: PresentationFrame.Body) {
        attachedPresentations.clients[id]?.answer(body)
    }

    private func attachedEffects(for id: Foundation.UUID) -> RemotePresentationEffects {
        let store = localStore
        return RemotePresentationEffects(
            status: { [weak self] status in
                store.applyRemoteStatus(status, forSession: id)
                self?.rebuild()
            },
            snapshotStatus: { [weak self] status in
                store.applyRemoteSnapshotStatus(status, forSession: id)
                self?.rebuild()
            },
            hud: { [weak self] hud in self?.showReplicaHud(in: store, sessionID: id, hud: hud) },
            notify: { [weak self] notification in
                _ = self?.deliver(id, title: notification.title, body: notification.body,
                                  source: notification.source == "control" ? .control : .terminal)
            },
            connection: { [weak self] connection in
                log("native shell: presentation for attached [\(id)]: \(connection)")
                store.setRemoteConnection(connection, forSession: id)
                store.setRemoteStreamPaused(connection.pausesStream, forSession: id)
                if connection != .connected {
                    NativeCompanionFollower.shared.forget(id)
                    self?.dismissReplicaAsk(ifShownFor: id)
                    SessionPickBook.shared.dropReplicas(forSession: id)
                }
                self?.rebuild()
            },
            context: { [weak self] context in
                store.applyRemoteContext(context, forSession: id)
                self?.rebuild()
            },
            name: { [weak self] name in
                store.applyRemoteName(name, forSession: id)
                self?.syncAttachedName(id)
            },
            info: { [weak self] info in
                store.applyRemoteInfo(info, forSession: id)
                self?.rebuild()
            },
            mode: { [weak self] mode in
                store.setRemoteMode(mode, forSession: id)
                self?.rebuild()
            },
            askRequest: { [weak self] ask in
                self?.showReplicaAsk(in: store, sessionID: id, ask: ask) { [weak self] in self?.answerAttached(id, $0) } ?? false
            },
            askDismiss: { [weak self] ref in self?.dismissReplicaAsk(in: store, sessionID: id, ref: ref) },
            pickRequest: { [weak self] pick in
                self?.showReplicaPick(sessionID: id, pick: pick) { [weak self] in self?.answerAttached(id, $0) } ?? false
            },
            pickDismiss: { [weak self] ref in self?.dismissReplicaPick(sessionID: id, ref: ref) },
            sound: { [weak self] sound in
                guard let self, store.session(withID: id) != nil,
                      let name = sound.name ?? self.settings.blockedStatusSound, !name.isEmpty else { return }
                StatusSoundPlayer.shared.play(name, source: "attached")
            },
            layout: { [weak self] layout in self?.applyAttachedLayout(layout, forSession: id) },
            respawns: { [weak self] respawns, seed in self?.applyAttachedRespawns(respawns, seed: seed, forSession: id) },
            message: { store.emitRemoteMessage($0, forSession: id) },
            mail: { [weak self] mail in
                store.applyRemoteMail(mail, forSession: id)
                self?.rebuild()
            },
            companions: { NativeCompanionFollower.shared.receive($0, row: id) },
            // the origin's `session.progress` writes to the panes this row attaches; off drops them as it drops OSC
            progress: { progress in
                guard TerminalAppearance.config.progressStyle else { return }
                store.applyRemoteProgress(progress, forSession: id)
            },
            leadDevices: { [weak self] devices in
                store.applyRemoteLeadDevices(devices, forSession: id)
                self?.syncLeadCovers(of: id)
            },
            leads: { store.session(withID: id).map(store.originLeads) ?? [] },
            viewed: { [weak self] in self?.viewedAttachedPanes(id) ?? [] },
            // a PC in use defers the origin's phone alerts, as an attached Mac's report does
            inUse: { NativeOrigin.pcInUse() },
            ended: { [weak self] in
                log("native shell: the origin of attached [\(id)] ended")
                let removed = store.remoteSessionEnded(forSession: id)
                self?.closeHeldAttachedPanes(removed, of: id)
                self?.stopAttachedPresentation(id)
                self?.rebuild()
            },
            renamed: { [weak self] name in
                store.applyAcceptedRename(name, forSession: id)
                self?.syncAttachedName(id)
            },
            warn: { log(.warn, "native shell: presentation for attached [\(id)]: \($0)") })
    }
}

/// AttachedPaneLines is the command line a pane the origin added runs: the remote's `zmx attach`, leading the daemon, as
/// an attached row's first panes do.
private final class AttachedPaneLines: RemoteAttachLines {
    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String {
        let lead = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(lead, pane: local)
        return (try? RemoteHost(name: origin.host).attachCommandLine(endpoint: origin.endpoint, daemon: daemon, lead: lead)) ?? ""
    }

    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String { "" }
}
