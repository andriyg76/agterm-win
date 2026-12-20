import Foundation
import agtermCore

/// OriginCatalogSource is the catalog a viewer's hello resolves to: a local window's store, or a server window this
/// host shows to other hosts, relayed from its server's catalog (#763).
public enum OriginCatalogSource {
    case local(id: UUID, store: AppStore)
    case relay(key: String)

    public var id: UUID {
        switch self {
        case .local(let id, _): id
        case .relay(let key): NativeControl.remoteWindowID(key)
        }
    }
}

extension WindowBook {
    /// originWindowEntries is `WindowLibrary.originWindowEntries` over agterm-win's windows: the local windows `isOpen`
    /// says have a store, in library order, while `liveActive`, then the server windows shown to other hosts that `relays`
    /// can serve. Any other window is never listed, so a viewer is not offered what it cannot open (#613).
    public func originWindowEntries(liveActive: Bool = true, isOpen: (UUID) -> Bool,
                                    relays: (String) -> Bool = { _ in false }) -> [CatalogWindowEntry] {
        entries.filter { liveActive && isOpen($0.id) && ($0.exposed ?? true) }.map { CatalogWindowEntry(id: $0.id, name: $0.name) }
            + servers.filter { exposedServers.contains($0) && relays($0) }
            .map { CatalogWindowEntry(id: NativeControl.remoteWindowID($0), name: serverNames[$0] ?? $0) }
    }

    /// originCatalogStore is `WindowLibrary.originCatalogStore` over agterm-win's windows: a viewer's hello names a local
    /// window, served while `open` has its store, or a server window shown to other hosts, relayed while `relay` answers
    /// false: nil while it is closed or has no catalog yet, true when its own catalog is a relay, which goes one hop.
    /// Outside Live sessions a local window is refused like a missing one; a server window still relays.
    public func originCatalogStore(window: String?, liveActive: Bool, servers: [String], relay: (String) -> Bool? = { _ in nil },
                                   open: (UUID) -> AppStore?) -> Result<OriginCatalogSource, OriginCatalogRefusal> {
        guard let window else { return .failure(.noWindow) }
        guard let id = UUID(uuidString: window) else { return .failure(.unknown(window)) }
        if let server = (servers + liveWindows).first(where: { NativeControl.remoteWindowID($0) == id }) {
            let name = serverNames[server] ?? server
            guard exposedServers.contains(server) else { return .failure(.hidden(name)) }
            switch relay(server) {
            case nil: return .failure(.closed(name))
            case true?: return .failure(.remote(name))
            case false?: return .success(.relay(key: server))
            }
        }
        guard liveActive, let entry = entry(id) else { return .failure(.unknown(window)) }
        guard entry.exposed ?? true else { return .failure(.hidden(entry.name)) }
        guard let store = open(id) else { return .failure(.closed(entry.name)) }
        return .success(.local(id: id, store: store))
    }
}
