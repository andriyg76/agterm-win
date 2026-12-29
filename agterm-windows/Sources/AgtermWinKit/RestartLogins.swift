import Foundation

/// RestartLogins are a server window's restarts still waiting for their reply, by session and pane, so that pane's attach
/// can go past the window's login turn (#864).
///
/// The server holds a restarted pane's new program until a terminal attaches (`--attach-pending`) and replies only once
/// it ran; the restart's own command holds the window's login turn until that reply. An attach waiting for the turn would
/// wait for the reply, which waits for the attach, until the server's 10 s run out ("could not be verified in time").
/// The turn is there so a confirming SSH agent signs one login at a time, and by the time this pane can attach, the
/// restart's login is long through: the server has run its command. A pause (the agent refused, or the user cancelled a
/// question) still holds the attach; only the turn is skipped, and only for the pane being restarted.
public struct RestartLogins: Equatable, Sendable {
    public struct Pane: Hashable, Sendable {
        public let session: UUID
        public let pane: String

        public init(session: UUID, pane: String) {
            self.session = session
            self.pane = pane
        }
    }

    /// pending counts each pane's restarts in flight: a second one sent before the first replied ends only its own.
    private var pending: [Pane: Int] = [:]

    public init() {}

    public mutating func begin(_ pane: Pane) {
        pending[pane, default: 0] += 1
    }

    public mutating func end(_ pane: Pane) {
        guard let count = pending[pane] else { return }
        pending[pane] = count > 1 ? count - 1 : nil
    }

    /// skipsTurn is whether `pane`'s attach starts without waiting for the login turn: while one of its restarts waits
    /// for the reply, and never while logins are paused.
    public func skipsTurn(_ pane: Pane, paused: Bool) -> Bool {
        !paused && pending[pane] != nil
    }
}
