import Foundation
import agtermCore

/// WindowsLiveReset is Edit ▸ Preferences ▸ Reset Live Sessions… and `zmx.reset` on Windows, macOS's reset with one reason:
/// with no session host, `staleHost` cannot occur, and every daemon is the app's, which `unsupervised` would select
/// whole. Only a daemon created before the recorded zmx change is `outdated`.
public enum WindowsLiveReset {
    public enum Refusal: Equatable, Sendable {
        case notLive, listingFailed, inventoryIncomplete, nothingToReset

        public var message: String {
            switch self {
            case .notLive: "zmx.reset requires Live sessions mode both configured and active for this launch"
            case .listingFailed: "zmx.reset could not read the live session list"
            case .inventoryIncomplete: "zmx.reset refused: the pane inventory is incomplete"
            case .nothingToReset: "zmx.reset found no live session to reset"
            }
        }

        public var userMessage: String {
            switch self {
            case .notLive: L10n.t("liveReset.notLive")
            case .listingFailed: L10n.t("liveReset.listingFailed")
            case .inventoryIncomplete: L10n.t("liveReset.inventoryIncomplete")
            case .nothingToReset: L10n.t("liveReset.nothingToReset")
            }
        }
    }

    public enum Request: Equatable, Sendable {
        case refused(Refusal)
        case cancelled
        case confirmed(LiveReset.Selection)
    }

    /// request refuses in the Mac's order, then asks `confirm` unless the caller already confirmed.
    public static func request(live: Bool, selection: () -> LiveReset.Selection?, confirm: (LiveReset.Selection) -> Bool) -> Request {
        guard live else { return .refused(.notLive) }
        guard let selection = selection() else { return .refused(.listingFailed) }
        guard selection.inventoryComplete else { return .refused(.inventoryIncomplete) }
        guard !selection.targets.isEmpty else { return .refused(.nothingToReset) }
        return confirm(selection) ? .confirmed(selection) : .cancelled
    }

    /// response is `zmx.reset`'s reply, the dialog body as its text.
    public static func response(_ request: Request) -> ControlResponse {
        switch request {
        case .refused(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .cancelled: return ControlResponse(ok: false, error: "zmx.reset was cancelled")
        case .confirmed(let selection):
            var result = ControlResult(text: controlText(selection))
            let outdated = selection.outdatedSessionCount
            result.liveReset = ControlLiveResetStatus(sessions: selection.sessionCount, panes: selection.targets.count, pending: true,
                                                      outdated: outdated > 0 ? outdated : nil)
            return ControlResponse(ok: true, result: result)
        }
    }

    /// controlText is the dialog's body as `zmx.reset` answers it, in English whatever the interface's language.
    private static func controlText(_ selection: LiveReset.Selection) -> String {
        LiveReset.dialogText(sessionCount: selection.sessionCount, outdatedSessions: selection.outdatedSessionCount).body
            .replacingOccurrences(of: "Agterm quits", with: "agterm quits")
    }

    public static func dialogText(_ selection: LiveReset.Selection) -> (title: String, body: String) {
        let total = selection.sessionCount, outdated = selection.outdatedSessionCount
        var sentences = [L10n.plural("liveReset.dialog.willReset", count: total)]
        if outdated > 0 {
            sentences.append(outdated == total ? L10n.plural("liveReset.dialog.allOutdated", count: total)
                : L10n.plural("liveReset.dialog.someOutdated", count: outdated))
        }
        return (L10n.t("liveReset.dialog.title"), (sentences + [L10n.t("liveReset.dialog.relaunch")]).joined(separator: " "))
    }

    public static func select(claims: ZmxClaimWalk, records: [ZmxSessionRecord], outdatedBefore: Date?) -> LiveReset.Selection {
        LiveReset.select(claims: claims, records: records, outdatedBefore: outdatedBefore, classify: { _, _ in .unknown })
    }

    /// bundledZmxID is the staged zmx's revision folder, `zmx\<version>-<sha12>\zmx.exe`; any other layout (a source
    /// tree's vendor copy) has none, which turns the outdated reason off.
    public static func bundledZmxID(executablePath: String) -> String? {
        let folder = URL(fileURLWithPath: executablePath).deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent.lowercased() == "zmx" else { return nil }
        return folder.lastPathComponent
    }

    public static func notificationText(_ outcome: LiveReset.Outcome) -> String? {
        LiveReset.notificationText(outcome: outcome)?
            .replacingOccurrences(of: "Agterm ▸ Reset Live Sessions…", with: "Edit ▸ Preferences ▸ Reset Live Sessions…")
    }

    /// consume is the launch half, before the reap: a Live launch consumes the marker, narrows it against this launch's
    /// claims and listing, kills what still qualifies in one batch and waits for those leaders; any other launch drops
    /// the marker unread. A survivor needs no suppression here: Windows panes replay nothing, and a live daemon ignores
    /// its create-only payload.
    @MainActor
    public static func consume(_ store: LiveResetMarkerStore, live: Bool, claims: ZmxClaimWalk, client: ZmxClient, outdatedBefore: Date?,
                               isAlive: (Int32) -> Bool, pause: () -> Void = { Thread.sleep(forTimeInterval: 0.2) }, polls: Int = 50,
                               log: (String) -> Void = { _ in }) -> LiveReset.Outcome? {
        guard live else {
            store.remove()
            return nil
        }
        let marker: LiveReset.Marker
        do {
            guard let consumed = try store.consume() else { return nil }
            marker = consumed
        } catch {
            log("live reset: marker discarded: \(error)")
            return nil
        }
        let claimed = claims.complete ? Set(claims.claims.map(\.paneIdentity)) : nil
        let narrowed = LiveReset.narrow(marker: marker, claimed: claimed, records: client.listSessions(), outdatedBefore: outdatedBefore,
                                        classify: { _, _ in .unknown })
        let kill = narrowed.kill
        var survivors = Set(kill.map(\.leaderPID))
        if !kill.isEmpty {
            if !client.kill(names: kill.map(\.daemon)) { log("live reset: the batched kill did not complete; polling every leader anyway") }
            for _ in 0..<polls {
                survivors = survivors.filter(isAlive)
                if survivors.isEmpty { break }
                pause()
            }
        }
        let outcome = LiveReset.outcome(narrowed: narrowed, survivors: survivors, inventoryFailed: narrowed.inventoryFailed)
        store.removeConsumed()
        log("live reset: \(outcome.panes.killed) killed, \(outcome.panes.gone) gone, \(outcome.panes.skipped) skipped, "
            + "\(outcome.unconfirmed.count) unconfirmed")
        return outcome
    }
}
