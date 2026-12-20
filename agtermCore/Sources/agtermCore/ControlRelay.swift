import Foundation

/// ControlRelayRequest is what the hidden `zmx.relay` asks of the host showing a relayed window (#763), for its own
/// agtermctl serving another host's viewer there.
public struct ControlRelayRequest: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// attach is a pane or scratch attach, `target` naming its daemon.
        case attach
        /// paste is `paste receive` for a paste into one of the window's sessions.
        case paste
        /// check asks whether a running relay may go on: the window still served, and `target`'s daemon still listed.
        case check
    }

    public var kind: Kind
    /// lead is the viewer's `ZMX_MANAGED*` assignments, which an attach hands on to the window's host.
    public var lead: [String]?

    public init(kind: Kind, lead: [String]? = nil) {
        self.kind = kind
        self.lead = lead
    }
}

/// ControlRelayCommand is the command that carries a relayed window's attach, paste, overlay job or page on to the
/// window's host, which the asking agtermctl runs with its own stdio, and what it rechecks while that runs. A
/// `session.overlay.job.run` or `session.overlay.page.serve` reply carries it, refused, for a relayed window's job or
/// page.
public struct ControlRelayCommand: Codable, Sendable, Equatable {
    public var argv: [String]
    public var window: String
    public var daemon: String?

    public init(argv: [String], window: String, daemon: String? = nil) {
        self.argv = argv
        self.window = window
        self.daemon = daemon
    }
}

public struct ControlRelayRejection: Error, Equatable, Sendable {
    public let message: String
}

/// ControlZmxRelay is a `zmx.relay` request as the dispatcher validated it.
public struct ControlZmxRelay: Equatable, Sendable {
    public let window: UUID
    public let kind: ControlRelayRequest.Kind
    public let daemon: String?
    public let lead: ZmxLeadAttachment?

    public static func parse(_ request: ControlRequest) -> Result<ControlZmxRelay, ControlRelayRejection> {
        guard let relay = request.args?.relay else { return .failure(ControlRelayRejection(message: "zmx.relay requires a kind")) }
        guard let window = request.args?.window.flatMap(UUID.init(uuidString:)) else {
            return .failure(ControlRelayRejection(message: "zmx.relay requires a window id"))
        }
        let daemon = request.target?.trimmedOrNil
        if let daemon, !(ZmxSupport.isDaemonName(daemon) || ZmxSupport.isScratchDaemonName(daemon) || ZmxSupport.isOpaqueDaemonName(daemon)) {
            return .failure(ControlRelayRejection(message: "invalid daemon"))
        }
        if relay.kind == .attach, daemon == nil { return .failure(ControlRelayRejection(message: "zmx.relay attach requires a daemon")) }
        var lead: ZmxLeadAttachment?
        if let assignments = relay.lead, !assignments.isEmpty {
            guard let parsed = ZmxLeadAttachment(assignments: assignments) else {
                return .failure(ControlRelayRejection(message: "invalid ZMX_MANAGED assignments"))
            }
            lead = parsed
        }
        return .success(ControlZmxRelay(window: window, kind: relay.kind, daemon: daemon, lead: lead))
    }
}

extension ZmxLeadAttachment {
    /// init(assignments:) reads `assignments` back, nil without a plain nonce or with a word it does not know.
    public init?(assignments: [String]) {
        var values: [String: String] = [:]
        for assignment in assignments {
            let parts = assignment.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            values[String(parts[0])] = String(parts[1])
        }
        guard let nonce = values.removeValue(forKey: Self.nonceVariable), RemoteSession.isPlain(nonce) else { return nil }
        let claim = values.removeValue(forKey: Self.claimVariable)
        let reclaim = values.removeValue(forKey: Self.reclaimVariable)
        guard values.isEmpty, claim == nil || claim == "1", reclaim.map(RemoteSession.isPlain) ?? true else { return nil }
        self.init(nonce: nonce, claim: claim == "1", reclaim: reclaim)
    }
}

extension Session {
    /// relayWindow is the relayed window (#763) this row of another host's window shows, nil for any other row.
    public var relayWindow: UUID? { RelayCatalog.window(of: remotePresentation?.binding.origin?.endpoint) }
}
