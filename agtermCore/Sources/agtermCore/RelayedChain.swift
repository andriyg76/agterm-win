import Foundation

/// RelayedChain is how a relayed session reaches this host (#763): `host` runs it and `via` shows its window here.
public struct RelayedChain: Equatable, Sendable {
    public let host: String
    public let via: String

    public init(host: String, via: String) {
        self.host = host
        self.via = via
    }

    public var line: String { "\(host) via \(via)" }
    public var connecting: String { "Connecting to \(line)…" }
    public var unreachable: String { "\(via) unreachable" }
    public var tooltip: String { "Relayed: \(line)" }

    /// relayedHost reads the server out of a window label `via · name`, as `newRemoteWindow` names a window: `via` names
    /// a server window after its server. Nil for any other label.
    public static func relayedHost(windowLabel label: String, via: String) -> String? {
        let prefix = TerminalText.sanitized(via) + " · "
        guard label.hasPrefix(prefix) else { return nil }
        return String(label.dropFirst(prefix.count)).trimmedOrNil
    }
}

/// RemoteRowState is how a remote or relayed session's icon is drawn. The session's kind picks the shape; this only
/// dims it (connecting, ended) or slashes and dims it (offline).
public enum RemoteRowState: Equatable, Sendable {
    case attached, connecting, offline, ended
}

extension AppStore {
    /// isRelayedWindow is whether this remote window's host relays it from another host, so it cannot be shown again.
    public var isRelayedWindow: Bool { remoteActions?.mirror.catalog?.relay == true }

    /// relayedChain is `session`'s chain when it is a row of a relayed window, nil otherwise.
    public func relayedChain(of session: Session) -> RelayedChain? {
        guard let via = session.remoteHost, let window = session.relayWindow else { return nil }
        return RelayedChain(host: relayedHost ?? String(window.uuidString.prefix(8)).lowercased(), via: via)
    }

    /// remoteRowState is the look of a remote row's icon, from its window's catalog and its own stream; nil for a local row.
    public func remoteRowState(of session: Session) -> RemoteRowState? {
        guard session.remoteHost != nil else { return nil }
        if session.ended { return .ended }
        switch catalogState {
        case .connecting?: return .connecting
        case .disconnected?, .refused?: return .offline
        case .connected?, nil: break
        }
        switch session.remoteConnection {
        case .connecting?: return .connecting
        case .failed?: return .offline
        case .connected?, .unsupported?, nil: return .attached
        }
    }

    /// relayedInfo is a relayed row's info line: what its connection is doing, else its own line, else its chain.
    public func relayedInfo(of session: Session) -> String? {
        guard let chain = relayedChain(of: session) else { return nil }
        switch remoteRowState(of: session) {
        case .connecting?: return chain.connecting
        case .offline?: return chain.unreachable
        default: return session.effectiveInfo == nil ? chain.line : nil
        }
    }
}
