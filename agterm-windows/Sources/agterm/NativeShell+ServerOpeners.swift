import Foundation
import WinSDK
import AgtermWinKit
import NativeShim
import agtermCore

/// A server pane's files, copied here: an `open` rule that takes a clicked path runs on a copy (upstream #1465), and a
/// Ctrl+Alt+click saves one where the user picks (upstream #1472), as a Mac does for a remote pane.
extension NativeShell {
    /// saveProgressSeconds outlasts the longest copy, which `PendingOpenerClicks.readDeadline` ends, so the panel closes
    /// with the copy.
    private static let saveProgressSeconds = PendingOpenerClicks.readDeadline + 10

    /// installServerOpeners hands `remote`'s offers, refusals and ended streams to this window's openers.
    func installServerOpeners(_ remote: RemoteWindow) {
        remote.onLinkSnapshot = { [weak self, weak remote] id, snapshot in
            guard let remote else { return }
            self?.receiveLinkSnapshot(snapshot, session: id, remote: remote)
        }
        remote.onLinkClickRefused = { [weak self] click in self?.serverOpeners.finish(click) }
        remote.onLinkSaveRefused = { [weak self] click, reason in
            guard let self, serverOpeners.save(for: click) != nil else { return false }
            failOpener(click, saving: reason)
            return true
        }
        remote.onConnectionEnded = { [weak self] connection in
            guard let self else { return }
            for entry in serverOpeners.teardown(connection: connection) { reportOpener(entry, saving: .connectionLost) }
        }
    }

    /// bookOpener books a click in `terminal` of server session `id` when a rule may take the file; for `forwardLinkClick`.
    func bookOpener(raw: String, session id: Foundation.UUID, terminal: NativeTerminal?) -> (Foundation.UUID) -> (click: Foundation.UUID, selectors: [String])? {
        { [weak self, weak terminal] connection in
            defer { self?.tickServerOpeners() }
            return self?.serverOpeners.record(raw: raw, connection: connection, session: id, terminal: terminal)
        }
    }

    /// saveServerLink asks the server for the file a path Ctrl+Alt+clicked in a pane of session `id` names, to save it here.
    func saveServerLink(_ raw: String, pane: StatusPane?, of id: Foundation.UUID) {
        guard let server = server(of: id), case let (row, _)? = serverRow(id) else { return }
        let host = server.remote.host.name
        let hud = NativeRemoteAttachHud(host: self, session: id, action: L10n.t("shell.action.save"), progressSeconds: Self.saveProgressSeconds) { [weak self] in
            self?.present(.notice($0))
        }
        let save = ServerSave(host: host, raw: TerminalLink.portable(raw), session: id, hud: hud)
        let identity: Foundation.UUID? = switch pane {
        case .left: row.paneIdentity
        case .right: row.splitPaneIdentity
        case .scratch, nil: row.originScratch ?? row.scratchClientIdentity
        }
        let click = RemoteLinkClick(raw: save.raw, session: id, pane: identity, mode: settings.general.effectiveLinkOpenMode)
        let refusal = server.remote.saveLinkClick(click) { [weak self] connection in self?.serverOpeners.record(save, connection: connection) }
        if let refusal { return reportSave(save, text: refusal.message(host: host)) }
        tickServerOpeners()
    }

    /// receiveLinkSnapshot copies the file the server offered for a click booked here, then runs the click's rule on the
    /// copy or, for a save, asks where to put it. The offer is checked before anything is fetched, and the bytes against
    /// the offered size; an offer for no booked click, another stream or another name is dropped.
    private func receiveLinkSnapshot(_ snapshot: PresentationLinkSnapshot, session id: Foundation.UUID, remote: RemoteWindow) {
        guard let connection = remote.connections[id] else { return }
        let click = snapshot.click
        let opener: (rule: FileOpener, line: Int?)?
        if let (entry, rule) = serverOpeners.accept(snapshot, connection: connection, session: id) {
            opener = (rule, entry.line)
        } else if let save = serverOpeners.acceptSave(snapshot, connection: connection, session: id) {
            opener = nil
            save.hud.progress(L10n.t("remote.copying", ["name": snapshot.name, "host": save.host]))
        } else {
            return
        }
        let channel: ReplicaPageServeClient
        do {
            channel = try ReplicaPageServeClient.start(host: remote.host, token: snapshot.token)
        } catch {
            log(.warn, "native shell: the copy of \(snapshot.name) did not start: \(error)")
            return failOpener(click, saving: .connectionLost)
        }
        serverOpeners.begin(click, channel: channel)
        Task { @MainActor [weak self] in
            await self?.copySnapshot(snapshot, opener: opener, channel: channel, host: remote.host.name, session: id)
        }
    }

    // a nil opener is a save
    private func copySnapshot(_ snapshot: PresentationLinkSnapshot, opener: (rule: FileOpener, line: Int?)?,
                              channel: ReplicaPageServeClient, host: String, session id: Foundation.UUID) async {
        let click = snapshot.click
        let openers = serverOpeners
        let data: Data
        do {
            data = try await channel.fetch(path: snapshot.name, maxBytes: snapshot.size).data
            guard data.count == snapshot.size else { throw OpenerStaging.Failure.sizeMismatch }
        } catch {
            log(.warn, "native shell: the copy of \(snapshot.name) failed: \(error)")
            return failOpener(click)
        }
        guard openers.transfers(click, on: channel) else { return }
        openers.endTransfer(click)
        let staging = openers.staging
        let saves = opener == nil
        let staged = await Task.detached(priority: .userInitiated) {
            Result { try staging.stage(name: snapshot.name, data: data, size: snapshot.size, save: saves) }
        }.value
        guard case .success(let path) = staged else {
            if case .failure(let error) = staged { log(.warn, "native shell: staging \(snapshot.name) failed: \(error)") }
            return failOpener(click)
        }
        let native = TerminalLink.native(path)
        guard let opener else {
            guard openers.finish(click) != nil, let save = openers.takeSave(click) else { return staging.remove(path) }
            return await saveCopy(path, save, name: snapshot.name)
        }
        let terminal = openers.terminal(for: click)
        guard openers.finish(click) != nil else { return staging.remove(path) }
        if runCustomCommand(opener.rule.command, from: terminal, session: id, openerPath: native, openerLine: opener.line,
                            openerHost: host) != nil {
            staging.remove(path)
        }
    }

    /// saveCopy asks where the finished copy at `path` goes and puts it there. The copy is removed either way.
    private func saveCopy(_ path: String, _ save: ServerSave, name: String) async {
        save.hud.close()
        guard let target = chooseSaveTarget(save, name: name) else { return serverOpeners.staging.remove(path) }
        let staging = serverOpeners.staging
        let result = await Task.detached(priority: .userInitiated) {
            defer { staging.remove(path) }
            return Result { try staging.save(path, to: URL(fileURLWithPath: target)) }
        }.value
        guard case .failure(let error) = result else { return }
        log(.warn, "native shell: saving \(path) failed: \(error)")
        reportSave(save, text: String(describing: error))
    }

    /// chooseSaveTarget asks where the copy goes, in the system Save dialog over this window, opening in Downloads.
    private func chooseSaveTarget(_ save: ServerSave, name: String) -> String? {
        let downloads = (ProcessInfo.processInfo.environment["USERPROFILE"] ?? NSHomeDirectory()) + "\\Downloads"
        var chosen = [UInt16](repeating: 0, count: 32768)
        let title = L10n.t("shell.saveTitle", ["name": save.source])
        guard nt_save_file(UnsafeMutableRawPointer(window), Array(title.utf16) + [0], Array(downloads.utf16) + [0],
                           Array(name.utf16) + [0], &chosen, Int32(chosen.count)) == 1 else { return nil }
        return String(decoding: chosen.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// failOpener reports a click whose file could not be copied, once, by whichever path retires it first; `saving` is
    /// the reason a save shows.
    private func failOpener(_ click: Foundation.UUID, saving reason: RemoteLinkRefusal = .snapshotFailed) {
        guard let entry = serverOpeners.finish(click) else { return }
        reportOpener(entry, saving: reason)
    }

    private func reportOpener(_ entry: PendingOpenerClicks.Entry, saving reason: RemoteLinkRefusal) {
        if let save = serverOpeners.takeSave(entry.click) { return reportSave(save, text: reason.message(host: save.host)) }
        log(.warn, "native shell: an open rule's file on server session [\(entry.session)] was not copied")
        MessageBeep(UINT(MB_OK))
    }

    /// reportSave says why a save failed in a panel over its session, or as a notice when that panel cannot show; a
    /// refusal names the host itself, so the panel gives the path alone.
    private func reportSave(_ save: ServerSave, text: String) {
        save.hud.fail("\(save.shownPath): \(text)")
    }

    /// tickServerOpeners fails the copies that outlived the read deadline and the saves nothing answered, once a second
    /// while any click waits.
    func tickServerOpeners() {
        guard !serverOpenersTicking else { return }
        serverOpenersTicking = true
        Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                for entry in serverOpeners.overdue() { reportOpener(entry, saving: entry.inFlight ? .snapshotFailed : .noAnswer) }
                guard !serverOpeners.isIdle else {
                    serverOpenersTicking = false
                    return
                }
            }
        }
    }
}
