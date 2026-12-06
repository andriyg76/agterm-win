import Foundation

/// SessionSwitcher is the Ctrl+Tab recent-session switcher, macOS's `SessionSwitcher` and agterm-linux's
/// `SessionSwitcherModel`: Ctrl+Tab snapshots the window's most recently used sessions and highlights the previous one,
/// Tab while Ctrl is held walks the frozen list (Shift reverses), releasing Ctrl commits and Esc cancels.
public struct SessionSwitcher: Equatable, Sendable {
    /// maxCandidates caps the rows, shared with the title bar's recent-sessions menu, as on macOS.
    public static let maxCandidates = 10

    private var candidates: [UUID] = []
    private var index = 0

    public init() {}

    public var isActive: Bool { !candidates.isEmpty }
    public var current: UUID? { candidates.indices.contains(index) ? candidates[index] : nil }
    public var highlighted: Int { index }
    public var ordered: [UUID] { candidates }

    /// begin snapshots `recent`, most recent first; with fewer than two sessions there is nothing to switch to.
    public mutating func begin(_ recent: [UUID]) {
        guard recent.count >= 2 else { return end() }
        candidates = recent
        index = 1
    }

    public mutating func advance(reverse: Bool = false) {
        guard !candidates.isEmpty else { return }
        let count = candidates.count
        index = ((index + (reverse ? -1 : 1)) % count + count) % count
    }

    /// commitTarget is the highlighted session while it is still open; one closed mid-hold commits nothing, as on macOS.
    public func commitTarget(open: Set<UUID>) -> UUID? {
        guard let current, open.contains(current) else { return nil }
        return current
    }

    public mutating func end() {
        candidates = []
        index = 0
    }

    /// candidates are the sessions the switcher cycles: `recent` limited to the sessions the sidebar shows (the flagged
    /// view or the workspace filter narrow it), most recent first, capped at `maxCandidates`.
    public static func candidates(recent: [UUID], navigable: [UUID]) -> [UUID] {
        let shown = Set(navigable)
        return Array(recent.filter(shown.contains).prefix(maxCandidates))
    }

    /// menuCandidates are the recent-sessions menu's rows: the candidates less the session already selected.
    public static func menuCandidates(recent: [UUID], navigable: [UUID], selected: UUID?) -> [UUID] {
        let shown = Set(navigable)
        return Array(recent.filter { shown.contains($0) && $0 != selected }.prefix(maxCandidates))
    }

    /// canSwitch is macOS's `uiActionsEnabled`: a zoomed terminal, the dashboard, a pending pick or an open palette owns
    /// the keyboard, so a cycle neither begins nor commits under one.
    public static func canSwitch(zoomed: Bool, dashboardOpen: Bool, modalPending: Bool, paletteOpen: Bool) -> Bool {
        !(zoomed || dashboardOpen || modalPending || paletteOpen)
    }

    public enum Key: Equatable, Sendable {
        case cycle(reverse: Bool)
        case cancel
        case release
    }

    /// key classifies a keyboard message for the switcher: Ctrl+Tab and Ctrl+Shift+Tab (never with Alt or Win), Esc
    /// during a cycle, and the release of the last Ctrl key during a cycle.
    public static func key(virtualKey: Int32, down: Bool, control: Bool, shift: Bool, alt: Bool, win: Bool, active: Bool) -> Key? {
        switch virtualKey {
        case 0x09 where down && control && !alt && !win: return .cycle(reverse: shift)
        case 0x1B where down && active: return .cancel
        case 0x11, 0xA2, 0xA3: return !down && active && !control ? .release : nil
        default: return nil
        }
    }
}
