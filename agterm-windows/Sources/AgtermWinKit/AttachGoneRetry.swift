import Foundation

/// AttachGoneRetry decides whether a remote pane whose `zmx attach` did not get in attaches again. A server announces a
/// new pane (a split, a companion) before its daemon takes attaches, so the first attach either fails (exit 1, before
/// it reports a role) or, with no daemon yet, runs `RemoteSession`'s create-only guard, whose line ends the screen (a
/// Windows server's attach then exits 0, and ConPTY can drop that line at the exit, leaving a blank screen). The pane attaches again while the server still lists it, at most
/// `delays.count` times in a row and for `limit` from the run's first such exit, so a daemon that is really gone ends
/// the pane as before; a transport's own exit codes stay with the reconnect that handles them.
public struct AttachGoneRetry: Sendable {
    /// goneLine is what `RemoteSession.attachCommand`'s guard prints before it exits 1.
    public static let goneLine = "agterm: remote session is gone"
    static let delays: [Duration] = [.milliseconds(250), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3), .seconds(3)]
    /// the run ends this long after its first gone exit, however slowly its attaches fail
    static let limit: TimeInterval = 12
    /// a blank exit 0 this soon after the start is the guard's; a program that got in, cleared and exited took longer
    static let blankWindow: TimeInterval = 5

    private var attempts = 0
    private var began = Date.distantPast

    public init() {}

    /// next is the delay before the next attach, or nil to end the pane: the attach got in, the server no longer lists
    /// the pane, or the run's attempts are spent. `reportedLead` is whether the attach reported its role; `continuing`
    /// whether it was this run's own retry, any other attach starting a new run.
    public mutating func next(code: Int, screen: String, reportedLead: Bool, startedAt: Date = .distantFuture, listed: Bool,
                              continuing: Bool, now: Date = Date()) -> Duration? {
        let blank = code == 0 && Self.isBlank(screen) && now.timeIntervalSince(startedAt) < Self.blankWindow
        let notIn = !reportedLead && (code == 1 || blank)
        guard Self.endsWithGuard(screen) || notIn, listed else { return nil }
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
        bare(screen).hasSuffix(bare(goneLine))
    }

    /// isBlank is whether the attach left nothing on screen: one that got in shows the daemon's screen, an origin too old
    /// to report a role included, so its ordinary exit 0 still ends the pane unless it cleared the screen at once.
    static func isBlank(_ screen: String) -> Bool { bare(screen).isEmpty }

    private static func bare(_ text: String) -> String { text.filter { !$0.isWhitespace && $0 != "\0" } }
}
