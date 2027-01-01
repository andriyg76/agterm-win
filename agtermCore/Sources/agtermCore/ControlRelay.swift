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

extension ControlZmxRelay {
    /// answer is `zmx.relay`'s reply for a window whose far host is `host`, serving `catalog`: the command to that host
    /// for an attach or a paste, or whether a running one may go on. Every host that relays a window answers with it.
    public func answer(host: String, catalog: CatalogSnapshot) -> ControlResponse {
        let pane = daemon.flatMap { RelayCatalog.pane(named: $0, in: catalog) }
        if daemon != nil, pane == nil { return ControlResponse(ok: false, error: "the session is gone from the window") }
        let argv: [String]
        do {
            switch kind {
            case .check: return ControlResponse(ok: true)
            case .attach:
                guard let pane else { return ControlResponse(ok: false, error: "zmx.relay attach requires a daemon") }
                argv = try RemoteSession.attachCommand(host: host, endpoint: pane.endpoint, daemon: pane.daemon, lead: lead)
            case .paste: argv = try RemoteSession.pasteReceiveCommand(host: host)
            }
        } catch {
            return ControlResponse(ok: false, error: "no command reaches the window's host: \(error)")
        }
        var result = ControlResult()
        result.relay = ControlRelayCommand(argv: argv, window: window.uuidString, daemon: daemon)
        return ControlResponse(ok: true, result: result)
    }
}

extension ControlRelayCommand {
    /// redirect refuses a relayed window's overlay job or page with the command `command` builds for its host `host`,
    /// which the asking agtermctl runs instead of a stream.
    public static func redirect(window: UUID, host: String, command: (String) throws -> [String]) -> ControlResponse {
        guard let argv = try? command(host) else { return ControlResponse(ok: false, error: "no command reaches the window's host") }
        var result = ControlResult()
        result.relay = ControlRelayCommand(argv: argv, window: window.uuidString)
        return ControlResponse(ok: false, result: result, error: "served by the window's host")
    }
}

extension PresentationHub {
    /// relayedKinds are what a host agrees with a viewer of a relayed session (#763): the kinds it speaks to the far host,
    /// which it forwards, and a phone's `asks.only`, which it honors itself. A held question stays with the far host's phones,
    /// and `name` is left out: a viewer's `rename` is not forwarded, so it renames through the catalog.
    public static func relayedKinds(speaking kinds: [String]) -> Set<String> {
        Set(kinds).union([asksOnlyKind]).subtracting([heldQuestionKind, nameKind])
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
