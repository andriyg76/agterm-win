import Foundation

extension AppStore {
    /// settleRestoredCompletions is `WindowLibrary.settleRestoredCompletions` for one store a host builds outside a
    /// library, as agterm-win does: a saved completion stays only where `daemonProbe` finds the daemon that wrote it,
    /// and with no probe (any mode but Live) none does. A daemon the probe cannot read counts as gone, since nothing
    /// settles the store again in this run. Call it once after the launch reap, or at once for a reopened window.
    public func settleRestoredCompletions() {
        settleRestoredCompletions { pane in
            guard case .running(let leader) = daemonProbe?(pane) else { return .absent }
            return .running(leader: leader)
        }
    }
}

extension Session {
    /// showsRestoredStatus is whether the shown status is a restored completion no write has replaced, settled here or
    /// shown for an origin: a host that derives its status events from the shown status announces none for it.
    public var showsRestoredStatus: Bool { statusRestored }
}
