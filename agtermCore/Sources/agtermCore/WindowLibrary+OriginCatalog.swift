import Foundation

/// OriginCatalogRefusal is why a Mac does not serve a window's catalog. Only a closed window may open again, so it
/// is the one a viewer keeps retrying.
public enum OriginCatalogRefusal: Error, Equatable {
    case notLive
    case noWindow
    case unknown(String)
    case remote(String)
    case hidden(String)
    case closed(String)

    /// final is false for any window the host does not offer, which its viewers wait out: one refusal for unknown,
    /// remote, hidden and closed, so a viewer cannot tell a hidden window from one that does not exist.
    public var final: Bool {
        switch self {
        case .notLive, .noWindow: true
        case .unknown, .remote, .hidden, .closed: false
        }
    }

    public func message(host: String) -> String {
        switch self {
        case .notLive: "\(host) does not run Live sessions, which a remote window needs"
        case .noWindow: "the request names no window on \(host)"
        case .unknown, .remote, .hidden, .closed: Self.notOffered(host: host)
        }
    }

    /// notOffered is the one refusal for a window this host does not offer; it names neither the window nor why.
    public static func notOffered(host: String) -> String { "window not found on \(host)" }
}

extension WindowLibrary {
    /// OriginSource is what a viewer's hello resolves to: one of this host's own windows and the store its catalog is
    /// built from, or a server window this host shows to other hosts, relayed from its mirror (#763).
    public enum OriginSource: Equatable {
        case own(id: UUID, store: AppStore)
        case relay(id: UUID)

        public var id: UUID {
            switch self {
            case .own(let id, _), .relay(let id): id
            }
        }

        public static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.own(let a, let x), .own(let b, let y)): a == b && x === y
            case (.relay(let a), .relay(let b)): a == b
            default: false
            }
        }
    }

    /// originCandidate is window `info` as `OriginCatalogRule` weighs it; `relay` answers for a server window whether
    /// its catalog is a relay itself, nil while it has none to serve.
    func originCandidate(_ info: WindowInfo, relay: (UUID) -> Bool?) -> OriginWindowCandidate {
        guard let source = info.source else { return .own(name: info.name, exposed: info.isExposed, open: store(for: info.id) != nil) }
        guard source.originWindow == nil else { return .remote(name: info.name) }
        return .server(name: info.name, exposed: info.isExposed, relay: relay(info.id))
    }

    /// originWindowEntries is what an all-windows viewer is served, in window order: this Mac's own open windows while
    /// `liveActive`, and the server windows shown to other hosts that `relay` says can be served.
    public func originWindowEntries(liveActive: Bool = true, relay: (UUID) -> Bool? = { _ in nil }) -> [CatalogWindowEntry] {
        windows.filter { OriginCatalogRule.listed(originCandidate($0, relay: relay), liveActive: liveActive) }
            .map { CatalogWindowEntry(id: $0.id, name: $0.name) }
    }

    /// originSource resolves the window a viewer's hello names, by id (`OriginCatalogRule`).
    public func originSource(window: String?, liveActive: Bool, relay: (UUID) -> Bool? = { _ in nil })
        -> Result<OriginSource, OriginCatalogRefusal> {
        guard let window else { return .failure(.noWindow) }
        let entry = UUID(uuidString: window).flatMap { id in windows.first { $0.id == id } }
        let decision = OriginCatalogRule.serve(entry.map { originCandidate($0, relay: relay) }, window: window, liveActive: liveActive)
        switch (decision, entry) {
        case (.failure(let refusal), _): return .failure(refusal)
        case (.success(.relay), let entry?): return .success(.relay(id: entry.id))
        case (.success(.own), let entry?):
            guard let store = store(for: entry.id) else { return .failure(.closed(entry.name)) }
            return .success(.own(id: entry.id, store: store))
        case (.success, nil): return .failure(.unknown(window))
        }
    }
}
