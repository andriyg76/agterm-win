import AgtermWinKit
import Foundation
import agtermCore

/// NativeCompanionFollower attaches a companion its origin creates under an attached top-level row, as agterm-linux
/// b1445afb `LinuxCompanionFollower` does: the row's presentation stream carries the origin's membership list, core's
/// `companionsToFollow` picks what to attach, and one attach runs per row at a time. A member the origin listed when
/// the row attached is its baseline and never follows; a host's explicit creation holds it, so the two never race.
@MainActor
final class NativeCompanionFollower {
    static let shared = NativeCompanionFollower()

    private struct Row {
        var list: PresentationCompanions
        var generation: Int
        var pass: Int?
        var parked: Set<String> = []
        var retries: [String: (failures: Int, due: Date)] = [:]
    }

    private struct Target {
        let shell: NativeShell
        let store: AppStore
        let parent: String
        let host: String
        let endpoint: ControlZmxEndpoint
    }

    private enum Outcome { case handled, parked, retry }

    private var rows: [Foundation.UUID: Row] = [:]
    private var holds: [String: Int] = [:]
    private var counter = 0

    func receive(_ list: PresentationCompanions?, row id: Foundation.UUID) {
        guard let list else { return forget(id) }
        counter += 1
        let old = rows[id]
        let members = Set(list.members.map(\.id.uuidString))
        rows[id] = Row(list: list, generation: counter, pass: old?.pass, parked: (old?.parked ?? []).intersection(members),
                       retries: old?.retries ?? [:])
        drain(id)
    }

    func forget(_ id: Foundation.UUID) {
        rows[id] = nil
        Self.store(of: id)?.setFollowsCompanions(false, forSession: id)
    }

    /// hold keeps `host`'s rows from following while an explicit creation there attaches its own session.
    func hold(_ host: String) { holds[host, default: 0] += 1 }

    func release(_ host: String) {
        if let count = holds[host] { holds[host] = count > 1 ? count - 1 : nil }
        if holds[host] == nil { for id in Array(rows.keys) { drain(id) } }
    }

    private static func store(of id: Foundation.UUID) -> AppStore? {
        NativeApp.shells.first { $0.localStore.session(withID: id) != nil }?.localStore
    }

    private func target(_ id: Foundation.UUID) -> Target? {
        guard let shell = NativeApp.shells.first(where: { $0.localStore.session(withID: id) != nil }),
              let row = shell.localStore.session(withID: id), row.parentID == nil, let host = row.remoteHost,
              let binding = row.remotePresentation?.binding, !binding.catalogOwned, let origin = binding.origin,
              shell.attachedPresentations.clients[id]?.originSupports(PresentationHub.companionsKind) == true else { return nil }
        return Target(shell: shell, store: shell.localStore, parent: Self.originID(binding.remoteSessionID), host: host,
                      endpoint: origin.endpoint)
    }

    private func drain(_ id: Foundation.UUID) {
        let resolved = target(id)
        Self.store(of: id)?.setFollowsCompanions(rows[id] != nil && resolved != nil, forSession: id)
        guard let row = rows[id], let resolved else { return }
        let store = resolved.store
        guard store.session(withID: id)?.companionsBaselined == true else {
            store.baselineCompanions(row.list.members.map(\.id.uuidString), forSession: id)
            return
        }
        guard row.pass == nil, holds[resolved.host] == nil else { return }
        let follow = store.companionsToFollow(row.list, forSession: id, shown: Self.shown(host: resolved.host, endpoint: resolved.endpoint))
        if !follow.markOnly.isEmpty { Self.markHandled(follow.markOnly, parent: resolved.parent, host: resolved.host, endpoint: resolved.endpoint) }
        let wanted = Set(follow.attach.map(\.id.uuidString))
        rows[id]?.retries = row.retries.filter { wanted.contains($0.key) }
        let now = Date()
        // page companions show as page rows in their own step of #492; until then they wait parked
        guard let member = follow.attach.first(where: {
            $0.kind == .terminal && !row.parked.contains($0.id.uuidString) && (row.retries[$0.id.uuidString].map { $0.due <= now } ?? true)
        }) else {
            scheduleRetry(id, row: rows[id])
            return
        }
        counter += 1
        let pass = counter, generation = row.generation, child = member.id.uuidString
        rows[id]?.pass = pass
        Task { @MainActor [weak self] in
            let outcome = await self?.attach(child, row: id, parent: resolved.parent, host: resolved.host, endpoint: resolved.endpoint,
                                             generation: generation) ?? .handled
            self?.settle(outcome, row: id, child: child, pass: pass, generation: generation, parent: resolved.parent,
                         host: resolved.host, endpoint: resolved.endpoint)
        }
    }

    private func attach(_ child: String, row id: Foundation.UUID, parent: String, host: String, endpoint: ControlZmxEndpoint,
                        generation: Int) async -> Outcome {
        guard let shell = target(id)?.shell else { return .handled }
        let listing = await shell.remoteTree(host)
        guard listing.ok, let tree = listing.result?.remote else { return .retry }
        guard tree.endpoint == endpoint, let remote = tree.sessions.first(where: { Self.originID($0.id) == child }),
              remote.parent.map(Self.originID) == parent else { return .parked }
        // the list, the row and what is shown may have changed during the listing
        guard rows[id]?.generation == generation, rows[id]?.list.members.contains(where: { $0.id.uuidString == child }) == true,
              let current = target(id), current.parent == parent, current.host == host, holds[host] == nil,
              current.store.session(withID: id)?.followedCompanions.contains(child) == false,
              !Self.shown(host: host, endpoint: endpoint).contains(child) else { return .handled }
        let attached = current.shell.attachRow(host, remote, tree: tree, parent: id, select: false, workspace: nil, claimLead: false)
        log("native shell: follow companion \(remote.name) [\(child)] of \(host) under [\(id)]: \(attached.ok ? "ok" : attached.error ?? "refused")")
        return .handled
    }

    private func settle(_ outcome: Outcome, row id: Foundation.UUID, child: String, pass: Int, generation: Int, parent: String,
                        host: String, endpoint: ControlZmxEndpoint) {
        if case .handled = outcome { Self.markHandled([child], parent: parent, host: host, endpoint: endpoint) }
        guard rows[id]?.pass == pass else { return }
        rows[id]?.pass = nil
        if rows[id]?.generation == generation {
            switch outcome {
            case .handled: rows[id]?.retries[child] = nil
            case .parked:
                rows[id]?.retries[child] = nil
                rows[id]?.parked.insert(child)
            case .retry:
                let failures = (rows[id]?.retries[child]?.failures ?? 0) + 1
                rows[id]?.retries[child] = (failures, Date().addingTimeInterval(RemoteRetryBackoff.delay(afterFailures: failures)))
            }
        }
        drain(id)
    }

    // a retry that is not due yet drains again when it is
    private func scheduleRetry(_ id: Foundation.UUID, row: Row?) {
        guard let due = row?.retries.values.map(\.due).min() else { return }
        let wait = max(0, due.timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 50_000_000)
            self?.drain(id)
        }
    }

    /// shown is the origin session ids of `host`'s zmx at `endpoint` that a row in any window shows.
    private static func shown(host: String, endpoint: ControlZmxEndpoint) -> Set<String> {
        Set(rows(host: host, endpoint: endpoint).compactMap { $0.remotePresentation.map { originID($0.binding.remoteSessionID) } })
    }

    /// markHandled records `ids` as handled on every open row showing origin session `parent`, as a Mac's
    /// `markOriginCompanionsHandled` does for its open rows; a row not baselined yet takes them with its first list.
    private static func markHandled(_ ids: [String], parent: String, host: String, endpoint: ControlZmxEndpoint) {
        for shell in NativeApp.shells {
            for row in rows(host: host, endpoint: endpoint, in: [shell])
            where row.companionsBaselined && row.remotePresentation.map({ originID($0.binding.remoteSessionID) }) == parent {
                shell.localStore.baselineCompanions(ids, forSession: row.id)
            }
        }
    }

    private static func rows(host: String, endpoint: ControlZmxEndpoint, in shells: [NativeShell] = NativeApp.shells) -> [Session] {
        shells.flatMap { $0.localStore.workspaces.flatMap(\.sessions) }
            .filter { $0.remoteHost == host && $0.remotePresentation?.binding.origin?.endpoint == endpoint }
    }

    private static func originID(_ id: String) -> String { UUID(uuidString: id)?.uuidString ?? id }
}
