import Foundation

/// AutoFollow is Settings ▸ Agent Status ▸ Auto-follow blocked sessions for one window, the decision a Mac's
/// `AppStore+AutoFollow` makes: after the timeout with no typing or clicking, select the oldest blocked session.
/// A host window that lists server sessions beside its own decides over what its sidebar shows rather than one store;
/// agterm for Windows is the first such host (a fork delta until a Mac adopts it).
/// It has no clock: the window reports input and asks on its tick.
public struct AutoFollow: Sendable {
    public struct Row: Equatable, Sendable {
        public let id: UUID
        public let status: AgentStatus?
        public let changedAt: Date?
        /// since is when the session entered its status, which a blocked status set again over blocked keeps.
        public let since: Date?

        public init(id: UUID, status: AgentStatus?, changedAt: Date?, since: Date? = nil) {
            self.id = id
            self.status = status
            self.changedAt = changedAt
            self.since = since
        }
    }

    public private(set) var timeout: TimeInterval?
    public private(set) var stayOnActive = false
    private var since = Date.distantPast
    private var armed = false
    /// marks are each session's status and when it entered it, so a leave and re-entry between two ticks is a change too.
    private var marks: [UUID: Mark] = [:]
    /// consumed holds the blocked sessions already followed to, by when they entered blocked: muted until they leave it
    /// and enter it again, between two ticks too.
    private var consumed: [UUID: Date?] = [:]

    public init() {}

    public mutating func set(timeout: TimeInterval?, stayOnActive: Bool, now: Date) {
        guard timeout != self.timeout || stayOnActive != self.stayOnActive else { return }
        (self.timeout, self.stayOnActive) = (timeout, stayOnActive)
        rearm(now)
    }

    /// noteInput is a key typed or a click in the window; a selection the window makes on its own is not.
    public mutating func noteInput(now: Date) { rearm(now) }

    /// tick returns the session to select now, nil to stay. A change in any session's status gives the same grace a key
    /// does; a fire that selects nothing waits for the next input or change, as a Mac's does.
    public mutating func tick(now: Date, current: UUID?, rows: [Row], suppressed: Bool) -> UUID? {
        let seen = Dictionary(rows.compactMap { row in row.status.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let latest = Dictionary(rows.compactMap { row in row.status.map { (row.id, Mark(status: $0, since: row.since)) } },
                                uniquingKeysWith: { first, _ in first })
        if latest != marks {
            // the grace runs from the change itself when its time is known, never before the last input
            let changedAt = latest.filter { marks[$0.key] != $0.value }.compactMap(\.value.since).max()
            marks = latest
            rearm(min(now, max(changedAt ?? now, since)))
        }
        let entered = Dictionary(rows.map { ($0.id, $0.since) }, uniquingKeysWith: { first, _ in first })
        consumed = consumed.filter { seen[$0.key] == .blocked && entered[$0.key] == $0.value }
        guard let timeout, armed, now.timeIntervalSince(since) >= timeout else { return nil }
        armed = false
        guard !suppressed else { return nil }
        let blocked = rows.filter { $0.status == .blocked && consumed[$0.id] == nil }
        guard let target = AppStore.autoFollowTarget(current: current.flatMap { seen[$0] }, stayOnActive: stayOnActive,
                                                     blocked: blocked.map { ($0.id, $0.changedAt) }) else { return nil }
        consumed.updateValue(entered[target] ?? nil, forKey: target)
        return target
    }

    private struct Mark: Equatable, Sendable {
        let status: AgentStatus
        let since: Date?
    }

    private mutating func rearm(_ now: Date) {
        since = now
        armed = timeout != nil
    }
}

/// AttentionWalk is attention navigation under Attention navigation crosses windows: the next session that needs
/// attention after the selected one, through the windows in order and around, a Mac's `WindowLibrary.attentionStep`.
public enum AttentionWalk {
    public struct Window: Sendable {
        public let id: UUID
        /// sessions are the window's sessions in sidebar order, each with whether navigation stops on it.
        public let sessions: [(id: UUID, stops: Bool)]

        public init(id: UUID, sessions: [(id: UUID, stops: Bool)]) {
            self.id = id
            self.sessions = sessions
        }
    }

    /// step answers the window and session to land on from `selected` in window `from`, nil when none needs attention.
    public static func step(from: UUID, selected: UUID?, in windows: [Window], forward: Bool) -> (window: UUID, session: UUID)? {
        guard let start = windows.firstIndex(where: { $0.id == from }) else { return nil }
        let flat = windows.flatMap { window in window.sessions.map { (window: window.id, session: $0.id, stops: $0.stops) } }
        guard !flat.isEmpty else { return nil }
        // with nothing selected the walk starts where the window's sessions begin
        let begin = windows[..<start].reduce(0) { $0 + $1.sessions.count }
        let origin = selected.flatMap { id in flat.firstIndex { $0.window == from && $0.session == id } } ?? (forward ? begin - 1 : begin)
        for offset in 1...flat.count {
            let index = ((origin + (forward ? offset : -offset)) % flat.count + flat.count) % flat.count
            if flat[index].stops { return (flat[index].window, flat[index].session) }
        }
        return nil
    }
}
