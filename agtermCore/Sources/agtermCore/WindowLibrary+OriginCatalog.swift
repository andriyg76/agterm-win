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
    /// originWindowEntries is what an all-windows viewer is served: this Mac's own open windows, in window order.
    public func originWindowEntries() -> [CatalogWindowEntry] {
        windows.filter { !$0.isRemote && $0.isExposed && store(for: $0.id) != nil }.map { CatalogWindowEntry(id: $0.id, name: $0.name) }
    }

    /// originCatalogStore resolves the window a viewer's hello names, by id, to the store its catalog is built from.
    public func originCatalogStore(window: String?, liveActive: Bool) -> Result<(id: UUID, store: AppStore), OriginCatalogRefusal> {
        guard liveActive else { return .failure(.notLive) }
        guard let window else { return .failure(.noWindow) }
        guard let entry = UUID(uuidString: window).flatMap({ id in windows.first { $0.id == id } }) else {
            return .failure(.unknown(window))
        }
        guard !entry.isRemote else { return .failure(.remote(entry.name)) }
        guard entry.isExposed else { return .failure(.hidden(entry.name)) }
        guard let store = store(for: entry.id) else { return .failure(.closed(entry.name)) }
        return .success((entry.id, store))
    }
}
