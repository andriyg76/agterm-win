import Foundation

/// OriginWindowCandidate is a window a viewer's hello may name, as the host serving catalogs sees it (#763).
public enum OriginWindowCandidate: Equatable, Sendable {
    /// own is one of the host's own windows: whether `window.expose` offers it, and whether it is open.
    case own(name: String, exposed: Bool, open: Bool)
    /// server is a server window the host can relay: whether it is shown to other hosts, and `relay`, nil while it has no
    /// catalog to serve (closed, not connected, no snapshot yet), true when its own catalog is a relay.
    case server(name: String, exposed: Bool, relay: Bool?)
    /// remote is a window the host never serves onward.
    case remote(name: String)
}

/// OriginCatalogServe is how a served window's catalog is built: from the host's own store, or relayed from a server
/// window's mirror (`RelayCatalog`).
public enum OriginCatalogServe: Equatable, Sendable {
    case own
    case relay
}

/// OriginCatalogRule decides which windows a host serves to viewers and offers to all-windows viewers. Every host that
/// serves catalogs (the Mac, agterm-win) maps its windows to a candidate and calls it, so both refuse alike.
public enum OriginCatalogRule {
    /// serve resolves candidate `candidate` for a hello naming `window`; nil is a window the host does not know.
    /// A server window is relayed once shown and servable: a relay goes one hop. Outside Live sessions an own window is
    /// refused like a missing one, while a server window still relays.
    public static func serve(_ candidate: OriginWindowCandidate?, window: String, liveActive: Bool)
        -> Result<OriginCatalogServe, OriginCatalogRefusal> {
        switch candidate {
        case nil: return .failure(.unknown(window))
        case .remote(let name): return .failure(.remote(name))
        case .server(let name, let exposed, let relay):
            guard exposed else { return .failure(.hidden(name)) }
            switch relay {
            case nil: return .failure(.closed(name))
            case true?: return .failure(.remote(name))
            case false?: return .success(.relay)
            }
        case .own(let name, let exposed, let open):
            guard liveActive else { return .failure(.unknown(window)) }
            guard exposed else { return .failure(.hidden(name)) }
            guard open else { return .failure(.closed(name)) }
            return .success(.own)
        }
    }

    /// listed is whether an all-windows viewer is offered `candidate`: exactly the windows a hello would be served.
    public static func listed(_ candidate: OriginWindowCandidate, liveActive: Bool) -> Bool {
        if case .success = serve(candidate, window: "", liveActive: liveActive) { return true }
        return false
    }
}
