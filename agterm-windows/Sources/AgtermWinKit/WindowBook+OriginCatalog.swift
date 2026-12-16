import Foundation
import agtermCore

extension WindowBook {
    /// originWindowEntries is `WindowLibrary.originWindowEntries` over agterm-win's windows: the local windows `isOpen`
    /// says have a store, in library order. Server windows and a Live sessions host's windows are never listed: they are
    /// kept in `servers` and `closedServers`, never in `entries`, so a viewer is not offered what it cannot open (#613).
    public func originWindowEntries(isOpen: (UUID) -> Bool) -> [CatalogWindowEntry] {
        entries.filter { isOpen($0.id) }.map { CatalogWindowEntry(id: $0.id, name: $0.name) }
    }

    /// originCatalogStore is `WindowLibrary.originCatalogStore` over agterm-win's windows: a viewer's hello names a local
    /// window, served while `open` has its store; a server window's tree belongs to its server, so it is refused as remote.
    public func originCatalogStore(window: String?, liveActive: Bool, servers: [String],
                                   open: (UUID) -> AppStore?) -> Result<(id: UUID, store: AppStore), OriginCatalogRefusal> {
        guard liveActive else { return .failure(.notLive) }
        guard let window else { return .failure(.noWindow) }
        guard let id = UUID(uuidString: window) else { return .failure(.unknown(window)) }
        if let server = (servers + liveWindows).first(where: { NativeControl.remoteWindowID($0) == id }) {
            return .failure(.remote(serverNames[server] ?? server))
        }
        guard let entry = entry(id) else { return .failure(.unknown(window)) }
        guard let store = open(id) else { return .failure(.closed(entry.name)) }
        return .success((id, store))
    }
}
