import Foundation

/// AttachGoneRetry decides whether a remote pane whose `zmx attach` did not get in attaches again. A server announces a
/// new pane (a split, a companion) before its daemon takes attaches, so the first attach either fails (exit 1, before
/// it reports a role) or, with no daemon yet, runs `RemoteSession`'s create-only guard, whose line ends the screen (a
/// Windows server's attach then exits 0). The pane attaches again while the server still lists it, at most
/// `delays.count` times in a row and for `limit` from the run's first such exit, so a daemon that is really gone ends
/// the pane as before; a transport's own exit codes stay with the reconnect that handles them.
public struct AttachGoneRetry: Sendable {
    /// goneLine is what `RemoteSession.attachCommand`'s guard prints before it exits 1.
    public static let goneLine = "agterm: remote session is gone"
    static let delays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3), .seconds(3)]
    /// the run ends this long after its first gone exit, however slowly its attaches fail
    static let limit: TimeInterval = 12

    private var attempts = 0
    private var began = Date.distantPast

    public init() {}

    /// next is the delay before the next attach, or nil to end the pane: the attach got in, the server no longer lists
    /// the pane, or the run's attempts are spent. `reportedLead` is whether the attach reported its role; `continuing`
    /// whether it was this run's own retry, any other attach starting a new run.
    public mutating func next(code: Int, screen: String, reportedLead: Bool, listed: Bool, continuing: Bool,
                              now: Date = Date()) -> Duration? {
        guard Self.endsWithGuard(screen) || (code == 1 && !reportedLead), listed else { return nil }
        if !continuing {
            attempts = 0
            began = now
        }
        guard attempts < Self.delays.count, now.timeIntervalSince(began) < Self.limit else { return nil }
        defer { attempts += 1 }
        return Self.delays[attempts]
    }

    /// endsWithGuard is whether the guard's line is the last the attach printed, so a program's earlier output of it does not
    /// count. A row wrapped at a space loses that space at its end, so whitespace takes no part in the match.
    static func endsWithGuard(_ screen: String) -> Bool {
        let bare = { (text: String) in text.filter { !$0.isWhitespace && $0 != "\0" } }
        return bare(screen).hasSuffix(bare(goneLine))
    }
}
