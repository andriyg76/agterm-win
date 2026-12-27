import Foundation

extension AppStore {
    /// Persists the current state eagerly, after every structural mutation and on terminate. Cancels any
    /// pending debounced save first, so a `save()` (incl. the quit-flush) writes the latest snapshot and no
    /// stale write fires afterward. A failure is logged and swallowed — a disk error must not kill the model.
    /// With a queued writer (agterm-server) it returns once the snapshot is encoded and queued: a write that fails
    /// later is reported by the writer, shows in the control tree's `snapshotUnsaved` until a later write lands, and
    /// the next save writes the newest state again. The foreground samples it carried are dropped as if it landed.
    public func save() {
        persist(waiting: false)
    }

    /// `save()` that REPORTS whether the write landed, for a caller whose acknowledgement must not outrun the
    /// disk. `setRestoreCommand` is the one today: a "cleared" ack that never reached disk would leave the
    /// old shell line armed on every launch. With a queued writer it waits for the write.
    @discardableResult
    public func saveChecked() -> Bool {
        persist(waiting: true)
    }

    @discardableResult
    private func persist(waiting: Bool) -> Bool {
        saveDebouncer.cancel()
        do {
            try persistence.save(snapshot())
        } catch {
            snapshotUnsaved = true
            log("save failed: \(error)")
            return false
        }
        // a save that does not wait leaves the disk's answer to the writer, which the control tree asks
        guard !waiting || persistence.flush() else {
            snapshotUnsaved = true
            if waiting { log("save failed: the write did not land") }
            return false
        }
        workspaces.flatMap(\.sessions).forEach { $0.dropUnsavedForegroundSamples() }
        snapshotUnsaved = false
        snapshotDidSave?()
        return true
    }

    /// Debounces a `save()`, coalescing the rapid selection/font writes; used only by
    /// `selectSession`/`setFontSize`, while structural mutations call `save()` immediately.
    func scheduleSave() {
        saveDebouncer.schedule(after: AppStore.saveDebounceInterval) { [weak self] in
            self?.save()
        }
    }

    /// Drops any pending debounced save WITHOUT writing, unlike `save()`, which cancels then writes. Used when
    /// the owning window is being deleted (`WindowLibrary.removeWindow`): a save scheduled just before the
    /// delete must be dropped, else it fires afterward and re-creates the per-window file as an orphan.
    public func cancelPendingSave() {
        saveDebouncer.cancel()
    }
}
