import Foundation

/// BadgeReset is a terminal host's side of Settings ▸ Notifications ▸ Badge reset: typing in a session lowers its unseen
/// badge when `AppSettings.badgeReset` says the keystroke does, as a Mac's pane input closure (`agtermApp`'s
/// `onUserInput`) does, while the session's delivered banners stay. Fork delta: macOS decides it inline; agterm-win calls
/// it for its local panes and for the counts it keeps for server rows.
public enum BadgeReset {
    /// clears is whether `keystroke` lowers a badge of `unseen` notifications under `reset`; never one already at zero.
    public static func clears(unseen: Int, keystroke: StatusKeystroke, reset: StatusReset) -> Bool {
        unseen > 0 && reset.clearsBadge(on: keystroke)
    }
}

public extension AppStore {
    /// clearUnseen(by:) lowers session `id`'s badge when `BadgeReset.clears` says `keystroke` does; true when it did.
    @discardableResult
    func clearUnseen(by keystroke: StatusKeystroke, reset: StatusReset, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), BadgeReset.clears(unseen: session.unseenCount, keystroke: keystroke, reset: reset) else {
            return false
        }
        clearUnseen(id)
        return true
    }
}
