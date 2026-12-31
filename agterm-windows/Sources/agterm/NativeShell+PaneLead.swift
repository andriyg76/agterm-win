import AgtermWinKit
import Foundation
import agtermCore

/// The Windows side of explicit zmx leadership, after agterm-linux's AppController+PaneLead: a pane's zmx client reports
/// its role, a pane that does not lead is covered, and taking the lead is a fresh attach of the same daemon. A Windows
/// terminal is reused for the new attach, since its start replaces the console and drops the old client's output.
extension NativeShell {
    /// startUnderZmx starts `terminal` as an attach of pane `paneIdentity`'s daemon with `lead`; false when Live is off.
    func startUnderZmx(_ terminal: NativeTerminal, commandLine: String, directory: String?, environment: [String: String],
                       paneIdentity: Foundation.UUID, run: PaneRun?, lead: ZmxLeadAttachment, reattaching: Bool = false) -> Bool {
        guard let wrapped = zmx.start(commandLine, paneIdentity: paneIdentity, environment: environment, run: run, lead: lead) else {
            return false
        }
        ZmxLeadBook.shared.begin(lead, pane: paneIdentity, reattaching: reattaching)
        terminal.backedByZmx = true
        // a surviving daemon keeps its program, so a reattach replays nothing
        terminal.reattach = { [weak self, weak terminal] lead in
            guard let self, let terminal else { return }
            _ = startUnderZmx(terminal, commandLine: commandLine, directory: directory, environment: environment,
                              paneIdentity: paneIdentity, run: nil, lead: lead, reattaching: true)
            syncLeadCover(terminal)
            localStore.leadRoleChanged()
        }
        terminal.start(wrapped.commandLine, directory: directory, environment: wrapped.environment)
        syncLeadCover(terminal)
        return true
    }

    /// reportPaneLead takes a role report; one from an attachment this pane already replaced carries its old token and
    /// the book drops it.
    func reportPaneLead(_ title: String, from terminal: NativeTerminal) {
        guard let notice = ZmxLeadNotice(title: title), let (pane, store) = leadPane(of: terminal),
              let role = ZmxLeadBook.shared.apply(notice, pane: pane) else { return }
        RemoteRespawnBook.shared.acknowledged(pane: pane)
        log(.trace, "native shell: pane \(pane) reports lead role \(role.rawValue)")
        syncLeadCover(terminal)
        // each attach reports its role, so a shown completion whose daemon this attach found replaced clears here
        store.leadRoleChanged(pane: pane)
        if ZmxLeadBook.shared.takeClaim(pane: pane), role != .leader {
            terminal.reattach?(ZmxLeadAttachment(claim: true))
            return
        }
        // without the claim, so this attach leads only if nobody claimed the pane in the meantime
        if role == .unowned { terminal.reattach?(ZmxLeadAttachment(claim: false)) }
    }

    /// takePaneLead is a key or a click on the cover, and `session.lead`.
    func takePaneLead(_ terminal: NativeTerminal) {
        guard let pane = leadPane(of: terminal)?.pane else { return }
        let book = ZmxLeadBook.shared
        if book.reattaching(pane: pane) {
            // a reconnect or the unowned retry attaches without the claim; its first report takes the lead
            if book.states[pane]?.attachment.claim == false { book.claimOnReport(pane: pane) }
            return
        }
        guard book.covered(pane: pane) else { return }
        log("native shell: taking the lead of pane \(pane)")
        terminal.reattach?(ZmxLeadAttachment(claim: true))
    }

    /// disconnectedRefusal is why a remote pane takes no input (upstream d1696328f): it waits for its host to answer, or
    /// its daemon stopped there, so nothing reads what is sent.
    func disconnectedRefusal(_ terminal: NativeTerminal) -> String? {
        guard let (pane, store) = leadPane(of: terminal) else { return nil }
        if RemoteReconnectBook.shared.waiting(pane: pane) { return "pane is not connected; it is waiting for its host to answer" }
        guard let row = store.workspaces.lazy.flatMap(\.sessions).first(where: { $0.paneIdentity == pane || $0.splitPaneIdentity == pane }),
              row.remoteHost != nil || store !== localStore else { return nil }
        let stopped = row.ended || row.catalogPaneHeld(pane) || store.remotePaneIsHeld(pane, forSession: row.id)
        return stopped ? "pane is not connected; it has stopped on its host" : nil
    }

    /// syncLeadCover shows the Mac's PaneLeadCover wording over a pane that does not lead.
    func syncLeadCover(_ terminal: NativeTerminal) {
        let found = leadPane(of: terminal)
        let pane = found?.pane
        if let pane, let entry = RemoteReconnectBook.shared.entries[pane] {
            terminal.leadCover = reconnectCover(entry.session)
            return
        }
        guard ZmxLeadBook.shared.covered(pane: pane), let state = pane.flatMap({ ZmxLeadBook.shared.states[$0] }) else {
            terminal.leadCover = nil
            return
        }
        let device = found?.store.workspaces.lazy.flatMap(\.sessions).first { $0.paneIdentity == pane || $0.splitPaneIdentity == pane }?
            .leadDevice(ofPane: pane)
        let title = if state.reattaching, state.attachment.claim { L10n.t("lead.takingOver") }
            else if state.reattaching || state.role == .unowned { L10n.t("lead.reconnecting") }
            else if let device { L10n.t("lead.inUseFrom", ["device": device.displayName]) } else { L10n.t("lead.inUseElsewhere") }
        let hint = !state.reattaching || !state.attachment.claim ? L10n.t("lead.pressToUse") : nil
        terminal.leadCover = (title, hint)
    }

    /// leadPane is the pane `terminal` attaches and the store whose row holds it: a local pane's own identity, or the
    /// catalog pane a server session's terminal attached.
    func leadPane(of terminal: NativeTerminal) -> (pane: Foundation.UUID, store: AppStore)? {
        if let pane = UUID(uuidString: terminal.paneToken) { return (pane, localStore) }
        guard let (id, entry) = serverDeck.first(where: { $0.value.primary === terminal || $0.value.split === terminal }),
              case let (row, store)? = serverRow(id) else { return nil }
        if terminal === entry.primary { return (row.paneIdentity, store) }
        guard entry.panes.split != nil, let split = row.splitPaneIdentity else { return nil }
        return (split, store)
    }

    /// reattachServerPane attaches a server session's pane again with `lead`, in the same terminal; false when the
    /// catalog does not list the pane yet.
    @discardableResult
    func reattachServerPane(_ terminal: NativeTerminal, of id: Foundation.UUID, lead: ZmxLeadAttachment) -> Bool {
        guard let remote = server(of: id)?.remote, let (pane, store) = leadPane(of: terminal),
              let listed = remote.listedPane(pane, of: id), let line = remote.attachLine(listed, lead: lead) else { return false }
        ZmxLeadBook.shared.begin(lead, pane: pane, reattaching: true)
        RemoteRespawnBook.shared.attachStarted(pane: pane, session: id)
        // only an outstanding wait: a probe that just answered keeps its history, so a pane that drops again backs off
        if RemoteReconnectBook.shared.entries[pane] != nil { RemoteReconnectBook.shared.cancel(pane: pane) }
        terminal.start(line, environment: serverPaneEnvironment)
        syncLeadCover(terminal)
        store.leadRoleChanged()
        return true
    }

    /// leadRestartedPane is the shell side of the host requirement, for an attached row and a server session alike.
    func leadRestartedPane(_ identity: Foundation.UUID, session id: Foundation.UUID) {
        guard let row = local(id)?.stored ?? serverRow(id)?.row, let role = row.paneRole(forIdentity: identity),
              row.rendersPane(role) else { return }
        let terminal = leadTerminal(id, pane: role == .left ? .left : .right)
        log("native shell: leading restarted pane \(identity) of [\(id)]")
        terminal?.reattach?(ZmxLeadAttachment(claim: true))
    }

    /// leadTerminal is the terminal `pane` names in session `id`: the focused one when nil.
    private func leadTerminal(_ id: Foundation.UUID, pane: StatusPane?) -> NativeTerminal? {
        if local(id) == nil, let entry = serverDeck[id] {
            switch pane {
            case .left: return entry.primary
            case .right: return serverPane(.split, of: id)
            case .scratch: return serverPane(.scratch, of: id)
            case nil: return serverRow(id)?.row.splitFocused == true ? serverPane(.split, of: id) ?? entry.primary : entry.primary
            }
        }
        guard let session = local(id) else { return nil }
        switch pane {
        case .left: return session.terminal
        case .right: return session.splitTerminal
        case .scratch: return session.scratch
        case nil: return session.split?.focused == true ? session.splitTerminal ?? session.terminal : session.terminal
        }
    }

    func leadCovered(_ id: Foundation.UUID, pane: StatusPane?) -> Bool {
        ZmxLeadBook.shared.covered(pane: leadTerminal(id, pane: pane).flatMap { leadPane(of: $0)?.pane })
    }

    /// takeLead is `session.lead` with the Mac's refusals; a pane that already leads answers ok.
    func takeLead(_ id: Foundation.UUID, pane: StatusPane) -> String? {
        if local(id) == nil, serverDeck[id] != nil { return takeServerLead(id, pane: pane) }
        guard let session = local(id) else { return "pane has no lead to take" }
        if pane == .right, session.splitTerminal == nil { return session.stored.hasSplit ? "session not realized" : "session has no split pane" }
        // a Windows scratch never runs under a daemon
        if pane == .scratch, session.scratch?.backedByZmx != true { return "the scratch terminal has no lead" }
        guard let terminal = leadTerminal(id, pane: pane), let identity = UUID(uuidString: terminal.paneToken) else {
            return "session not realized"
        }
        guard ZmxLeadBook.shared.role(pane: identity) != nil || ZmxLeadBook.shared.covered(pane: identity) else {
            return "pane has no lead to take"
        }
        takePaneLead(terminal)
        return nil
    }

    /// takeServerLead is `session.lead` on a server session's pane; its scratch attaches without a lead.
    private func takeServerLead(_ id: Foundation.UUID, pane: StatusPane) -> String? {
        if pane == .scratch { return "the scratch terminal has no lead" }
        if pane == .right, serverPane(.split, of: id) == nil {
            return serverRow(id)?.row.hasSplit == true ? "session not realized" : "session has no split pane"
        }
        guard let terminal = leadTerminal(id, pane: pane), let identity = leadPane(of: terminal)?.pane else { return "session not realized" }
        guard ZmxLeadBook.shared.role(pane: identity) != nil || ZmxLeadBook.shared.covered(pane: identity) else {
            return "pane has no lead to take"
        }
        takePaneLead(terminal)
        return nil
    }
}
