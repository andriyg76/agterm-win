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
        guard let notice = ZmxLeadNotice(title: title), let pane = UUID(uuidString: terminal.paneToken),
              let role = ZmxLeadBook.shared.apply(notice, pane: pane) else { return }
        RemoteRespawnBook.shared.acknowledged(pane: pane)
        log("native shell: pane \(pane) reports lead role \(role.rawValue)")
        syncLeadCover(terminal)
        localStore.leadRoleChanged()
        if ZmxLeadBook.shared.takeClaim(pane: pane), role != .leader {
            terminal.reattach?(ZmxLeadAttachment(claim: true))
            return
        }
        // without the claim, so this attach leads only if nobody claimed the pane in the meantime
        if role == .unowned { terminal.reattach?(ZmxLeadAttachment(claim: false)) }
    }

    /// takePaneLead is a key or a click on the cover, and `session.lead`.
    func takePaneLead(_ terminal: NativeTerminal) {
        guard let pane = UUID(uuidString: terminal.paneToken) else { return }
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

    /// syncLeadCover shows the Mac's PaneLeadCover wording over a pane that does not lead.
    func syncLeadCover(_ terminal: NativeTerminal) {
        let pane = UUID(uuidString: terminal.paneToken)
        guard ZmxLeadBook.shared.covered(pane: pane), let state = pane.flatMap({ ZmxLeadBook.shared.states[$0] }) else {
            terminal.leadCover = nil
            return
        }
        let device = localStore.workspaces.lazy.flatMap(\.sessions).first { $0.paneIdentity == pane || $0.splitPaneIdentity == pane }?
            .leadDevice(ofPane: pane)
        let title = if state.reattaching, state.attachment.claim { "Taking over…" }
            else if state.reattaching || state.role == .unowned { "Reconnecting…" }
            else if let device { "In use from \(device.displayName)" } else { "In use from another computer" }
        let hint = !state.reattaching || !state.attachment.claim ? "Press any key or click to use it here" : nil
        terminal.leadCover = (title, hint)
    }

    /// leadTerminal is the terminal `pane` names in session `id`: the focused one when nil.
    private func leadTerminal(_ id: Foundation.UUID, pane: StatusPane?) -> NativeTerminal? {
        guard let session = local(id) else { return nil }
        switch pane {
        case .left: return session.terminal
        case .right: return session.splitTerminal
        case .scratch: return session.scratch
        case nil: return session.split?.focused == true ? session.splitTerminal ?? session.terminal : session.terminal
        }
    }

    func leadCovered(_ id: Foundation.UUID, pane: StatusPane?) -> Bool {
        ZmxLeadBook.shared.covered(pane: leadTerminal(id, pane: pane).flatMap { UUID(uuidString: $0.paneToken) })
    }

    /// takeLead is `session.lead` with the Mac's refusals; a pane that already leads answers ok.
    func takeLead(_ id: Foundation.UUID, pane: StatusPane) -> String? {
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
}
