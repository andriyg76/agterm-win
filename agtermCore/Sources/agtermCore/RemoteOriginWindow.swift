import Foundation

/// RemoteOriginWindow picks which of a Mac host's windows a remote window shows, from that host's `window.list`.
public enum RemoteOriginWindow {
    /// Refusal is why no window was chosen; `ambiguous` is the one a picker answers by asking.
    public enum Refusal: Error, Equatable, Sendable {
        case ambiguous(String)
        case none(String)
        case unknown(String)

        public var message: String {
            switch self {
            case .ambiguous(let text), .none(let text), .unknown(let text): text
            }
        }
    }

    /// offered is the windows a picker lists, in the host's order: open, not hidden by `window.expose`, and never a
    /// relay. A host's own window older than the flag reports no `exposed` and is offered; its server window is
    /// offered only once shown to other hosts (#763), which an older host never reports.
    public static func offered(_ windows: [ControlWindowNode]) -> [ControlWindowNode] {
        windows.filter { $0.open && $0.relay != true && ($0.remote == nil ? $0.exposed != false : $0.exposed == true) }
    }

    /// choose resolves `requested` (an id or unique prefix) among `windows`, or takes the one offered window when
    /// nothing was requested.
    public static func choose(host: String, windows: [ControlWindowNode], requested: String?) -> Result<ControlWindowNode, Refusal> {
        guard let requested = requested?.trimmedOrNil else {
            let offered = offered(windows)
            guard let first = offered.first else { return .failure(.none("\(host) has no open window")) }
            guard offered.count > 1 else { return .success(first) }
            let names = offered.map { "\($0.id.prefix(8).lowercased()) \($0.name)" }.joined(separator: ", ")
            return .failure(.ambiguous("\(host) has \(offered.count) open windows; name one with --origin-window: \(names)"))
        }
        let ids = windows.compactMap { UUID(uuidString: $0.id) }
        guard case .resolved(let id) = ControlResolve.resolve(requested, candidates: ids, active: nil),
              let window = windows.first(where: { UUID(uuidString: $0.id) == id }) else {
            return .failure(.unknown("\(host) has no window \(requested)"))
        }
        if window.relay == true { return .failure(.unknown("window \(window.name) on \(host) is relayed from another host: a relay goes one hop")) }
        if window.remote != nil, window.exposed != true { return .failure(.unknown("window \(window.name) on \(host) is a remote window itself")) }
        if window.exposed == false { return .failure(.unknown(OriginCatalogRefusal.hidden(window.name).message(host: host))) }
        if !window.open { return .failure(.unknown("window \(window.name) is closed on \(host)")) }
        return .success(window)
    }
}
