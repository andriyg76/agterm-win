import Foundation

// MARK: - Per-session restore-command override

/// The persisted per-pane restore-command override behind the control channel's `session.restore`. Split out
/// of the main `AppStore` body for the file-size budget, like `AppStore+Status.swift`; the stored state lives
/// on `Session` and this operates over it.
extension AppStore {
    /// Sets a pane's persisted `session.restore` pin (`Session.restoreCommand`), the control channel's single
    /// mutation point. Saves at once, so a hook's write survives a SIGKILL; an unchanged value skips the save.
    ///
    /// A write never arms a line in this run. A restored pane whose shell has not started, such as a hidden
    /// split, gets a pending `""`, so neither the replaced line nor its capture or creation command runs.
    ///
    /// Returns whether the value is now on disk: a false "cleared" would leave the old command running on every
    /// launch. A failed save is rolled back in memory, or the unchanged-value guard would swallow the retry.
    /// Also false for an unknown id, the scratch pane and a right pane that does not exist.
    @discardableResult
    public func setRestoreCommand(_ value: String?, pane: StatusPane, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), pane != .scratch, pane != .right || session.splitTerminal != nil else { return false }
        // no key path: a write through one called a null pointer in the Windows release build (--static-swift-stdlib)
        func put(_ command: String?) {
            if pane == .left { session.restoreCommand = command } else { session.splitRestoreCommand = command }
        }
        let previous = pane == .left ? session.restoreCommand : session.splitRestoreCommand
        guard previous != value else { return true }
        put(value)
        guard saveChecked() else {
            put(previous)
            return false
        }
        let surface = pane == .left ? session.surface : session.splitSurface
        let notStarted = session.wasRestored && surface?.isRealized != true
        if pane == .left {
            if notStarted || session.pendingRestoreCommand != nil { session.pendingRestoreCommand = "" }
        } else if notStarted || session.pendingSplitRestoreCommand != nil {
            session.pendingSplitRestoreCommand = ""
        }
        return true
    }
}
