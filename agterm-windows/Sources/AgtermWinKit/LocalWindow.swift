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
        func emptyStore(_ persistence: PersistenceStore) -> AppStore {
            AppStore(persistence: persistence, recentClosedStore: recentClosed(stateDirectory: stateDirectory),
                     controlEventSink: controlEventSink, paneFinalizer: paneFinalizer, daemonProbe: daemonProbe)
        }
        // a problem lasts the run: a held file is not looked at again however it reads now, and a broken one's notice and
        // unknown panes stay after the window saved a new file in its place
        if let held = problems[window], held.keepsFile { return (heldStore(held, emptyStore), nil) }
        let store = emptyStore(persistence)
        // only a file known to be missing makes a new window; one that cannot be looked at is read, which reports it
        guard !isMissing(file(stateDirectory: stateDirectory, window: window)) else {
            store.ensureRoot()
            if window == id { importLegacy(legacy, selected: legacySelected, into: store) }
            return (store, problems[window] == nil ? [] : nil)
        }
        let loaded: Snapshot
        switch read(file(stateDirectory: stateDirectory, window: window)) {
        case .read(let read):
            loaded = read
        case .problem(let problem):
            problems[window] = problem
            // a moved-aside file leaves the name free for the window's new tree
            let empty = problem.keepsFile ? heldStore(problem, emptyStore) : store
            empty.ensureRoot()
            // nil: the panes that file claimed are unknown, so a Live launch ends none of them
            return (empty, nil)
        }
        var upgradable = loaded
        let upgrade = PaneIdentityInventory.upgrade(&upgradable)
        let snapshot = upgradable
        // the launch arms each captured argv once, in slots a save never writes, as `WindowLibrary.loadStore` does; saving
        // now strips the file, so a launch that dies before its panes start cannot replay them twice
        store.restore(from: snapshot, launchRestore: true)
        store.ensureRoot()
        let carriedCaptures = snapshot.workspaces.contains { workspace in
            workspace.sessions.contains { $0.foregroundCommand != nil || $0.splitForegroundCommand != nil }
        }
        if upgrade.changed || carriedCaptures { store.save() }
        return (store, problems[window] == nil ? upgrade.identities : nil)
    }

    /// heldStore is an empty window whose file this run keeps as it is: its store writes nothing.
    private static func heldStore(_ problem: LoadProblem, _ make: (PersistenceStore) -> AppStore) -> AppStore {
        let persistence = PersistenceStore(directory: URL(fileURLWithPath: problem.heldDirectory), fileName: problem.heldFileName,
                                           writer: HeldFileWriter(problem.heldReason))
        let store = make(persistence)
        store.ensureRoot()
        return store
    }

    /// problems are the windows whose saved file did not read in this run, for each window's notice.
    public private(set) static var problems: [UUID: LoadProblem] = [:]

    /// LoadProblem is why a window's saved file did not read.
    public enum LoadProblem: Equatable, Sendable {
        /// busy is a file that stayed unreadable through the retries (another program holds it, a slow disk): nothing is
        /// wrong with it, so it stays as it is and this run saves nothing over it.
        case busy(path: String, reason: String)
        /// newer is a file a newer agterm wrote (its format `format`): it stays where that agterm finds it again, and this
        /// run saves nothing over it.
        case newer(path: String, format: Int)
        /// broken is a file that read but did not decode. It was moved aside to `keptAs`, and the window starts empty and
        /// saves as usual; a nil `keptAs` is a file the move failed on, which then stays and gets no write, as a busy one.
        case broken(path: String, reason: String, keptAs: String?)

        /// keepsFile is whether this run leaves the file where it is, and so must not write over it.
        public var keepsFile: Bool {
            if case .broken(_, _, let keptAs) = self { return keptAs == nil }
            return true
        }

        /// path is the file the window kept: where it stays, or where it was moved.
        public var path: String {
            switch self {
            case .busy(let path, _), .newer(let path, _): path
            case .broken(let path, _, let keptAs): keptAs ?? path
            }
        }

        /// notice is what the window says about its file.
        public var notice: String {
            let file = TerminalLink.native(path)
            switch self {
            case .busy(_, let reason):
                return "agterm could not read this window's saved sessions (\(reason)); \(file) stays as it is, "
                    + "and changes to this window are not saved until agterm starts again"
            case .newer(_, let format):
                return "This window's saved sessions were written by a newer agterm (format \(format)); \(file) stays as it is "
                    + "for that agterm, and changes to this window are not saved until you run it again"
            case .broken(_, let reason, nil):
                return "agterm could not read this window's saved sessions (\(reason)) or move them aside; \(file) stays as it is, "
                    + "and changes to this window are not saved until agterm starts again"
            case .broken(_, let reason, .some):
                return "agterm could not read this window's saved sessions (\(reason)); they are kept as \(file), "
                    + "and the window starts empty"
            }
        }

        /// logLine is the app log's line for the problem.
        public var logLine: String {
            switch self {
            case .busy(let path, let reason): "\(path) could not be read (\(reason)); kept as it is, no saves this run"
            case .newer(let path, let format): "\(path) is format \(format), newer than \(Snapshot.currentVersion); kept as it is, no saves this run"
            case .broken(let path, let reason, let keptAs):
                keptAs.map { "\(path) did not decode (\(reason)); moved to \($0)" } ?? "\(path) did not decode (\(reason)) and could not be moved; no saves this run"
            }
        }

        var heldReason: String { "\(path) is kept unchanged in this run" }

        /// the held window's own file, where its refused writes would have gone
        var heldDirectory: String { URL(fileURLWithPath: originalPath).deletingLastPathComponent().path }
        var heldFileName: String { URL(fileURLWithPath: originalPath).lastPathComponent }

        /// originalPath is the window's own file, wherever it was kept.
        var originalPath: String {
            switch self {
            case .busy(let path, _), .newer(let path, _), .broken(let path, _, _): path
            }
        }
    }

    enum ReadOutcome {
        case read(Snapshot)
        case problem(LoadProblem)
    }

    /// read reads and decodes a window file. A read that fails is tried again for a moment, since another program may
    /// hold the file; a file that reads but does not decode is moved aside before anything can write over it.
    static func read(_ url: URL, attempts: Int = 5, pause: TimeInterval = 0.2, now: Date = Date()) -> ReadOutcome {
        var data: Data?
        var failure = ""
        for attempt in 0..<attempts {
            do {
                data = try Data(contentsOf: url)
                break
            } catch {
                failure = shortReason(error)
                if attempt + 1 < attempts { Thread.sleep(forTimeInterval: pause) }
            }
        }
        guard let data else { return .problem(.busy(path: url.path, reason: failure)) }
        if let format = (try? JSONDecoder().decode(Format.self, from: data))?.version, format > Snapshot.currentVersion {
            return .problem(.newer(path: url.path, format: format))
        }
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: data)
            guard snapshot.version == Snapshot.currentVersion else {
                return .problem(moveAside(url, reason: "format \(snapshot.version)", now: now))
            }
            return .read(snapshot)
        } catch {
            return .problem(moveAside(url, reason: shortReason(error), now: now))
        }
    }

    /// Format reads only the file's format number, which a newer agterm's file still carries.
    private struct Format: Decodable {
        let version: Int?
    }

    /// moveAside renames a window file that did not decode to `<id>.unreadable-<time>.json` beside it.
    static func moveAside(_ url: URL, reason: String, now: Date) -> LoadProblem {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = url.deletingPathExtension().lastPathComponent + ".unreadable-\(formatter.string(from: now)).json"
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return .broken(path: url.path, reason: reason, keptAs: target.path)
        } catch {
            return .broken(path: url.path, reason: reason, keptAs: nil)
        }
    }

    /// isMissing is true only when looking the file up says it does not exist, its folder included; any other failure
    /// (access denied, a disk that does not answer) is not a missing file.
    public static func isMissing(_ url: URL) -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return false
        } catch {
            return isNotFound(error)
        }
    }

    /// isNotFound reads an error as "no such file or folder", here or in the error under it.
    public static func isNotFound(_ error: Error) -> Bool {
        let error = error as NSError
        // Win32 ERROR_FILE_NOT_FOUND and ERROR_PATH_NOT_FOUND, which Foundation on Windows carries under its Cocoa error
        let notFound = (error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code))
            || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
            || (error.domain == "NSWin32ErrorDomain" && [2, 3].contains(error.code))
        if notFound { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isNotFound) ?? false
    }

    /// shortReason is an error's first line, short enough for a notice.
    static func shortReason(_ error: Error) -> String {
        let text: String
        switch error {
        case DecodingError.dataCorrupted(let context): text = "not valid JSON: \(context.debugDescription)"
        case DecodingError.keyNotFound(let key, _): text = "no \(key.stringValue)"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            text = "unexpected value at \(context.codingPath.map(\.stringValue).joined(separator: "."))"
        default: text = (error as NSError).localizedDescription
        }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 120 ? String(line.prefix(120)) + "…" : line
    }

    /// HeldFileWriter refuses every write: the store of a window whose file this run keeps as it is.
    final class HeldFileWriter: AtomicFileWriter, @unchecked Sendable {
        struct Held: Error, CustomStringConvertible {
            let description: String
        }
        private let reason: String
        init(_ reason: String) { self.reason = reason }
        func write(_ data: Data, to url: URL) throws { throw Held(description: reason) }
        func pending(_ url: URL) -> Data? { nil }
        func flush(_ url: URL) -> Bool { false }
        func failed(_ url: URL) -> Bool { true }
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
