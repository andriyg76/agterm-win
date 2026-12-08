import Foundation
import agtermCore

/// ServerWindow is one remote's window, keyed as a Mac keys `WindowSource(host:originWindow:)`: agterm-server's is one per
/// remote, a Live sessions host's (a Mac or agterm-linux) one per window of that host it mirrors (#352).
public struct ServerWindow: Equatable, Sendable {
    public let host: String
    /// origin is the host's window this one mirrors, nil for agterm-server.
    public let origin: UUID?
    /// title names the window: the host, then the host window's name, as a Mac names its remote windows.
    public let title: String

    public init(host: String, origin: UUID? = nil, originName: String? = nil) {
        self.init(host: host, origin: origin,
                  title: origin.map { "\(host) · \(TerminalText.sanitized(originName ?? $0.uuidString.prefix(8).lowercased()))" } ?? host)
    }

    init(host: String, origin: UUID?, title: String) {
        self.host = host
        self.origin = origin
        self.title = title
    }

    public var id: UUID { NativeControl.remoteWindowID(host, origin: origin) }
}

/// LiveHostOrigin reads a remote's `version` answer to decide what `window.remote.open` opens there, as a Mac's
/// `remoteOrigin` does: a Live sessions host lists its windows, anything else is agterm-server.
public enum LiveHostOrigin: Equatable, Sendable {
    /// Refusal is why no window of a Live sessions host was opened, worded for the caller.
    public struct Refusal: Error, Equatable, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
    }

    /// server opens agterm-server's window, installing or starting it as before.
    case server
    /// listWindows asks the host's `window list` and picks one through `RemoteOriginWindow.choose`.
    case listWindows
    case refused(String)

    /// step is what to do after `version` answered `reply`, nil when it did not answer. A silent host is agterm-server
    /// (its window shows the connection and retries) unless a window was named or a window of it already mirrors a host
    /// window: that host is a Mac, which an origin-less window could never show.
    public static func step(_ reply: ControlResponse?, host: String, requested: String?, knownLive: Bool) -> LiveHostOrigin {
        guard let reply, reply.ok else {
            return requested != nil || knownLive ? .refused("\(host) did not answer") : .server
        }
        guard let mac = reply.result?.macCatalog else {
            return requested == nil ? .server : .refused("\(host) runs agterm-server, which has no windows to name")
        }
        return mac.live == false ? .refused(OriginCatalogRefusal.notLive.message(host: host)) : .listWindows
    }
}
