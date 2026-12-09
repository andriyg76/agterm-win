import Foundation
import agtermCore

/// LocalRecent is the local window's Recent Closed list as a Mac's `WindowLibrary` keeps it for one window: what its
/// store records on every close, newest first, and the reopen that brings an entry back into that store.
@MainActor
public struct LocalRecent {
    public let store: AppStore
    public let items: RecentClosedStore

    public init(store: AppStore, items: RecentClosedStore) {
        self.store = store
        self.items = items
    }

    public var list: [RecentClosedItem] { items.load() }

    /// remote is the closed rows attached from other hosts, newest first; their reopen runs on the origin.
    public var remote: [RemoteRecentClosedItem] { items.loadRemote() }

    /// newestRemote is the newest attached row's entry when it is newer than every local one, which Reopen Last Closed
    /// Item reopens instead.
    public var newestRemote: RemoteRecentClosedItem? {
        guard let remote = remote.first else { return nil }
        guard let local = list.first else { return remote }
        return remote.closedAt > local.closedAt ? remote : nil
    }

    /// removeRemote drops an attached row's entry once its session is shown here again.
    public func removeRemote(_ id: UUID) {
        items.remove(id)
    }

    /// lacksParent is a lone companion whose parent is neither open nor held by another entry, the one entry that
    /// cannot reopen.
    public func lacksParent(_ id: UUID) -> Bool {
        let all = list
        guard let parentID = all.first(where: { $0.id == id })?.session?.snapshot.parentID,
              store.session(withID: parentID) == nil else { return false }
        return !all.contains { $0.id != id && $0.restoresSession(parentID) }
    }

    /// reopen restores entry `id`, after its parent's entry for a lone companion whose parent is closed, and drops
    /// it from the list; false when nothing was restored.
    @discardableResult
    public func reopen(_ id: UUID) -> Bool {
        guard let item = list.first(where: { $0.id == id }) else { return false }
        if let parentID = item.session?.snapshot.parentID, store.session(withID: parentID) == nil {
            guard let parent = list.first(where: { $0.id != id && $0.restoresSession(parentID) }), reopen(parent.id) else { return false }
        }
        guard store.restoreRecentClosed(item) else { return false }
        items.remove(id)
        return true
    }

    /// clear empties the list; false when the file kept entries, since the store swallows a failed write.
    public func clear() -> Bool {
        items.clear()
        return list.isEmpty && remote.isEmpty
    }
}
