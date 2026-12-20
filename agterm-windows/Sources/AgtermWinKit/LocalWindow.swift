import Foundation
import agtermCore

/// LocalWindow is an agterm-win local window as agtermCore models a Mac window: a store whose root and named workspaces
/// hold the local sessions, saved in `windows/<id>.json`. A session's `initialCommand` is the program its pane runs.
/// `id` is the first window's, the one window of a build before named windows.
@MainActor
public enum LocalWindow {
    public nonisolated static let id = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    public static func persistence(stateDirectory: URL, window: UUID = id) -> PersistenceStore {
        PersistenceStore(directory: stateDirectory.appendingPathComponent("windows"), fileName: "\(window.uuidString).json")
    }

    /// recentClosed is the Recent Closed list beside the window files, `recent-closed.json` as on a Mac, which every
    /// window shares.
    public static func recentClosed(stateDirectory: URL) -> RecentClosedStore {
        RecentClosedStore(directory: stateDirectory)
    }

    public nonisolated static func file(stateDirectory: URL, window: UUID = id) -> URL {
        stateDirectory.appendingPathComponent("windows").appendingPathComponent("\(window.uuidString).json")
    }

    /// load reads window `window`'s saved tree. Without one the first window imports `legacy`, the sessions a build
    /// before workspaces kept in `native.json`, into the root, selecting `legacySelected` as that build did. `paneIdentities` are the panes the
    /// saved tree claims, each given an identity a file from before Live sessions lacked, as a Mac window's are; nil
    /// when the file could not be read, so a Live launch reaps nothing. `controlEventSink` takes the store's events.
    /// `daemonProbe`, given only for a Live launch, is the store's `AppStore.daemonProbe`; a saved completion it restores
    /// waits for `AppStore.settleRestoredCompletions`.
    public static func load(stateDirectory: URL, window: UUID = id, legacy: [NativeSettings.LocalSession] = [], legacySelected: Int? = nil,
                            controlEventSink: ((ControlEventDraft) -> Void)? = nil, paneFinalizer: (([UUID]) -> Void)? = nil,
                            daemonProbe: ((UUID) -> DaemonProbe)? = nil) -> (store: AppStore, paneIdentities: Set<UUID>?) {
        let persistence = persistence(stateDirectory: stateDirectory, window: window)
        let store = AppStore(persistence: persistence, recentClosedStore: recentClosed(stateDirectory: stateDirectory),
                             controlEventSink: controlEventSink, paneFinalizer: paneFinalizer, daemonProbe: daemonProbe)
        guard FileManager.default.fileExists(atPath: file(stateDirectory: stateDirectory, window: window).path) else {
            store.ensureRoot()
            if window == id { importLegacy(legacy, selected: legacySelected, into: store) }
            return (store, [])
        }
        guard var snapshot = try? persistence.loadChecked() else {
            store.restore(from: persistence.load())
            store.ensureRoot()
            return (store, nil)
        }
        let upgrade = PaneIdentityInventory.upgrade(&snapshot)
        // the launch arms each captured argv once, in slots a save never writes, as `WindowLibrary.loadStore` does; saving
        // now strips the file, so a launch that dies before its panes start cannot replay them twice
        store.restore(from: snapshot, launchRestore: true)
        store.ensureRoot()
        let carriedCaptures = snapshot.workspaces.contains { workspace in
            workspace.sessions.contains { $0.foregroundCommand != nil || $0.splitForegroundCommand != nil }
        }
        if upgrade.changed || carriedCaptures { store.save() }
        return (store, upgrade.identities)
    }

    static func importLegacy(_ legacy: [NativeSettings.LocalSession], selected: Int?, into store: AppStore) {
        guard let root = store.rootWorkspace?.id else { return }
        var imported: [UUID] = []
        for saved in legacy {
            guard let session = store.addSession(toWorkspace: root, cwd: saved.directory ?? "", command: saved.commandLine,
                                                 name: saved.customName, select: false) else { continue }
            if let split = saved.split {
                session.hasSplit = true
                session.isSplit = split.shown
                session.splitAxis = split.axis
                session.splitRatio = split.ratio
                session.splitFocused = split.focused
                session.splitCwd = split.directory
            }
            imported.append(session.id)
        }
        if let selected, imported.indices.contains(selected) { store.selectSession(imported[selected]) }
        store.save()
    }

    /// fallbackName is what a local session is called before its program reports a title or folder: the launch
    /// profile running its command, numbered after the first of the same profile in `earlier`.
    public nonisolated static func fallbackName(commandLine: String, profiles: [LaunchProfile], earlier: [String]) -> String {
        let base = profiles.first { $0.commandLine == commandLine }?.name ?? "Session"
        let siblings = earlier.filter { $0.hasPrefix(base) }.count
        return siblings == 0 ? base : "\(base) \(siblings + 1)"
    }
}
