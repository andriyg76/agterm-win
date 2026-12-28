import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// A server session's pane whose ssh lost the connection attaches again in the same terminal, as a Mac's
/// ControlServer+RemoteReconnect does: `RemoteReconnectBook` keeps the backoff, a probe through the host's own command
/// proves it answers, and the attach waits for the server's catalog to be back. A Mac learns of the loss from its POSIX
/// attach wrapper's notice; agterm-win runs the attach itself, so the attach's exit code says it.
extension NativeShell {
    static let reconnectTimer: UINT_PTR = 0xA6EB
    static let reconnectProbeDeadline = 10.0
    /// How long an attach exit that names no ssh failure watches the catalog, which shares the transport, notice a loss.
    static let catalogLossWatch = 30

    /// Windows OpenSSH ends with 255 on its own failure and with -1 when the server dropped the connection; a clean attach
    /// exit is the daemon ending, which the respawn path owns.
    static func lostLink(_ code: Int) -> Bool { code == 255 || code == -1 }

    /// A wsl.exe or docker attach ends with a code of its own when its transport goes, so any other failed exit counts as
    /// a loss once the server's catalog, carried by the same transport, is not connected either.
    func serverPaneEnded(_ terminal: NativeTerminal, of id: Foundation.UUID, code: Int) {
        guard !Self.lostLink(code) else { return paneLostLink(terminal, of: id, code: code) }
        guard code != 0 else { return }
        let connects = server(of: id)?.remote.store.catalogConnects
        Task { @MainActor [weak self, weak terminal] in
            for _ in 0..<Self.catalogLossWatch {
                try? await Task.sleep(for: .seconds(1))
                guard let self, let terminal, !terminal.running, let store = server(of: id)?.remote.store else { return }
                // a catalog not started yet has no state; the watch goes on until it reports one
                guard let state = store.catalogState else { continue }
                if state.isRefused { return }
                if state != .connected || store.catalogConnects != connects { return paneLostLink(terminal, of: id, code: code) }
            }
        }
    }

    private func paneLostLink(_ terminal: NativeTerminal, of id: Foundation.UUID, code: Int) {
        guard let server = server(of: id), let pane = waitingPane(of: terminal, in: id) else { return }
        log(.warn, "native shell: server pane \(pane) of [\(id)] lost its link (exit \(code)); it attaches again once \(server.remote.host.name) answers")
        // a scratch attaches with no lead; a pane takes back only the lead its dropped attach still holds
        let reclaim = terminal === serverDeck[id]?.scratch ? nil : ZmxLeadBook.shared.states[pane]?.reclaimAfterDrop
        RemoteReconnectBook.shared.wait(pane: pane, session: id, host: server.remote.host.name, cover: false, reclaim: reclaim, now: Date())
        terminal.leadCover = reconnectCover(id)
        if let window { SetTimer(window, Self.reconnectTimer, 1000, nil) }
    }

    func tickServerReconnects() {
        let book = RemoteReconnectBook.shared
        guard !book.isEmpty else {
            if let window { KillTimer(window, Self.reconnectTimer) }
            return
        }
        // a waiting pane can move to another window, and this one can close: every window showing one keeps a timer
        for shell in NativeApp.shells where shell !== self { shell.keepReconnectTimer() }
        releasePanesAfterRetry()
        for (pane, entry) in book.entries where !book.probing(pane: pane) {
            waitingServerTerminal(pane, of: entry.session)?.leadCover = reconnectCover(entry.session)
        }
        // the book is the app's: a due pane is probed for the window that shows it, whichever window's tick found it
        for pane in book.due(now: Date(), holding: { entry in NativeApp.shells.contains { $0.serverLoginsHeld(entry.session) } }) {
            guard let entry = book.entries[pane],
                  NativeApp.shells.contains(where: { $0.waitingServerTerminal(pane, of: entry.session) != nil }),
                  let argv = try? RemoteSession.probeCommand(host: entry.host) else {
                book.cancel(pane: pane)
                continue
            }
            let host = RemoteHost(name: entry.host), probe = entry.probe
            // a probe is a login of its own, so it takes the window's turn (#864); a held window probes no more
            let logins = NativeApp.shells.lazy.compactMap { $0.server(of: entry.session) }.first?.remote.logins
            Task { @MainActor in
                var login: LoginPause.Login?
                if let logins {
                    // held while it waited: this probe counts as failed, and the hold keeps the next one off
                    guard let taken = await logins.take() else {
                        _ = book.finished(pane: pane, probe: probe, ok: false, now: Date())
                        return
                    }
                    login = taken
                }
                let ran = await Task.detached { (try? host.run(argv, deadline: Self.reconnectProbeDeadline)) ?? (status: -1, stdout: "", stderr: "") }.value
                login?.done()
                // a probe the SSH agent refused pauses the window's logins, as a refused catalog or stream login does; one
                // whose wait ended meanwhile says nothing about the window any more
                let current = book.probing(pane: pane) && book.entries[pane]?.probe == probe
                if current, RemoteLink.refusedByAgent(status: ran.status, stderr: ran.stderr) {
                    NativeApp.shells.lazy.compactMap { $0.server(of: entry.session) }.first?.remote.logins.hold()
                }
                guard let entry = book.finished(pane: pane, probe: probe, ok: ran.status == 0, stderr: ran.stderr, now: Date()) else { return }
                // the window that asked may have closed while the probe ran; the pane attaches wherever it is shown now
                guard let owner = NativeApp.shells.first(where: { $0.waitingServerTerminal(pane, of: entry.session) != nil }) else {
                    return book.cancel(pane: pane)
                }
                owner.attachLostPane(pane, entry)
            }
        }
    }

    /// attachLostPane attaches a pane whose host answered, once its server's catalog is connected; until then it waits on.
    private func attachLostPane(_ pane: Foundation.UUID, _ entry: RemoteReconnectBook.Entry) {
        guard let terminal = waitingServerTerminal(pane, of: entry.session) else { return }
        // a catalog that does not list the pane yet leaves it waiting for the next probe
        let wait = { RemoteReconnectBook.shared.wait(pane: pane, session: entry.session, host: entry.host, cover: entry.cover,
                                                     reclaim: entry.reclaim, now: Date()) }
        guard let store = server(of: entry.session)?.remote.store, store.catalogState == .connected else { return wait() }
        if let deck = serverDeck[entry.session], terminal === deck.scratch, let command = deck.panes.scratch {
            log("native shell: server scratch \(pane) of [\(entry.session)] attaches again")
            terminal.leadCover = nil
            terminal.start(command, environment: serverPaneEnvironment)
            return
        }
        guard reattachServerPane(terminal, of: entry.session, lead: ZmxLeadAttachment(claim: false, reclaim: entry.reclaim)) else { return wait() }
        log("native shell: server pane \(pane) of [\(entry.session)] attaches again")
        store.remotePaneResumed(pane, forSession: entry.session)
    }

    /// serverLoginsHeld is whether session `id`'s server window takes no new login for its panes: its logins are paused
    /// after the SSH agent refused one, or its Retry is still logging the catalog in.
    func serverLoginsHeld(_ id: Foundation.UUID) -> Bool {
        guard let server = server(of: id) else { return false }
        return server.remote.logins.paused || server.panesAwaitCatalog
    }

    /// reconnectCover is what a pane waiting to attach again says: that it waits for the window's Retry while the logins
    /// are paused, which a pane saying only "Reconnecting…" would hide.
    func reconnectCover(_ id: Foundation.UUID) -> (title: String, hint: String?) {
        guard let logins = server(of: id)?.remote.logins, logins.paused else { return ("Reconnecting…", nil) }
        if logins.cancelled != nil { return ("Paused", "The login was cancelled: Retry in the notice bar logs in again") }
        return ("Paused", "The SSH agent refused a login: Retry in the notice bar logs in again")
    }

    /// releasePanesAfterRetry lets the panes a Retry held probe at once, one server at a time, once its catalog is back.
    private func releasePanesAfterRetry() {
        for server in servers where server.panesAwaitCatalog && !server.remote.logins.paused {
            guard let state = server.remote.store.catalogState, state == .connected || state.isRefused else { continue }
            server.panesAwaitCatalog = false
            let sessions = Set(RemoteReconnectBook.shared.entries.values.map(\.session).filter { self.server(of: $0) === server })
            RemoteReconnectBook.shared.retryNow(sessions: sessions, now: Date())
        }
    }

    /// keepReconnectTimer runs this window's reconnect tick while it shows a pane waiting to attach again.
    func keepReconnectTimer() {
        let book = RemoteReconnectBook.shared
        guard let window, book.entries.contains(where: { waitingServerTerminal($0.key, of: $0.value.session) != nil }) else { return }
        SetTimer(window, Self.reconnectTimer, 1000, nil)
    }

    /// serverAttachStarted drops pane `pane`'s reconnect wait once another path attaches it, so a later probe does not
    /// replace that attach.
    func serverAttachStarted(_ pane: Foundation.UUID?, _ terminal: NativeTerminal) {
        guard let pane, RemoteReconnectBook.shared.entries[pane] != nil else { return }
        RemoteReconnectBook.shared.cancel(pane: pane)
        syncLeadCover(terminal)
    }

    /// The terminal still showing server pane `pane` of session `id`, nil once the session or its split is gone.
    fileprivate func waitingServerTerminal(_ pane: Foundation.UUID, of id: Foundation.UUID) -> NativeTerminal? {
        serverDeck[id]?.terminals.first { waitingPane(of: $0, in: id) == pane }
    }

    /// The pane a server terminal waits under: the pane it attaches, or for an attached scratch its daemon.
    private func waitingPane(of terminal: NativeTerminal, in id: Foundation.UUID) -> Foundation.UUID? {
        guard let entry = serverDeck[id], terminal === entry.scratch else { return leadPane(of: terminal)?.pane }
        return entry.panes.scratch == nil ? nil : serverRow(id)?.row.scratchDaemon?.identity
    }
}
