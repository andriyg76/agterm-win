import Foundation

/// The ids a close of several sessions acts on. macOS keeps these in `ControlServer+Companions`; a host closing a batch
/// computes them here, before the close, since the companions are gone after it.
extension AppStore {
    /// closeRoots drops a companion named beside its parent: the parent's close takes it and records it in its group.
    public func closeRoots(_ ids: [UUID]) -> [UUID] {
        let named = Set(ids)
        return ids.filter { session(withID: $0)?.parentID.map(named.contains) != true }
    }

    /// closingGroup is every id the close removes, each root followed by its companions.
    public func closingGroup(_ ids: [UUID]) -> [UUID] {
        closeRoots(ids).flatMap { [$0] + companions(of: $0).map(\.id) }
    }
}
