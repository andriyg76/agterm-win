import Foundation
import agtermCore

/// WindowBook is agterm-win's library of local windows, `windows.json` in a Mac's index format: the windows in order with
/// their names and whether each is open, and the frontmost one. Each window's tree is `windows/<id>.json`. A state
/// directory from before named windows has no index, and its one window, `LocalWindow.id`, becomes "window 1".
/// `servers` are the server windows open at the last quit (`ServerWindow`), kept as Mac remote entries so a launch reopens
/// them as a Mac reopens its remote windows; `closedServers` are a Live sessions host's closed windows, which stay listed
/// as a Mac's library keeps them. A closed agterm-server window is not kept: every remote lists one anyway.
public struct WindowBook: Equatable, Sendable {
    public private(set) var entries: [WindowEntry]
    public var frontmost: UUID?
    public private(set) var servers: [ServerWindow]
    public private(set) var closedServers: [ServerWindow]

    public init(entries: [WindowEntry], frontmost: UUID? = nil, servers: [ServerWindow] = [], closedServers: [ServerWindow] = []) {
        self.entries = entries
        self.frontmost = frontmost
        self.servers = servers
        self.closedServers = closedServers
    }

    /// liveWindows are every window of a Live sessions host this library knows, open or closed.
    public var liveWindows: [ServerWindow] { servers.filter { $0.origin != nil } + closedServers }

    public static func indexURL(stateDirectory: URL) -> URL { stateDirectory.appendingPathComponent("windows.json") }

    /// load reads the index; one that is missing, unreadable or names no local window counts as absent. Without one,
    /// "window 1" is open only when it holds sessions (`LocalWindow.file`, or `legacySessions` a build before workspaces
    /// kept in `native.json`); an empty one opens only as `launchIDs`' fallback, so a starting server window keeps it shut.
    public static func load(stateDirectory: URL, legacySessions: Bool = false) -> WindowBook {
        let held = legacySessions || FileManager.default.fileExists(atPath: LocalWindow.file(stateDirectory: stateDirectory).path)
        if let data = try? Data(contentsOf: indexURL(stateDirectory: stateDirectory)),
           let index = try? JSONDecoder().decode(WindowsIndex.self, from: data), index.version == WindowsIndex.currentVersion {
            let locals = index.windows.filter { $0.source == nil }
            let remotes = index.windows.compactMap { entry in
                entry.source.map { (window: ServerWindow(host: $0.host, origin: $0.originWindow, title: entry.name), open: entry.isOpen) }
            }
            let servers = remotes.filter(\.open).map(\.window)
            let closed = remotes.filter { !$0.open && $0.window.origin != nil }.map(\.window)
            if !locals.isEmpty { return WindowBook(entries: locals, frontmost: index.frontmost, servers: servers, closedServers: closed) }
            return WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: held)], frontmost: LocalWindow.id,
                              servers: servers, closedServers: closed)
        }
        return WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: held)], frontmost: LocalWindow.id)
    }

    public func save(stateDirectory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let remotes = servers.map { ($0, true) } + closedServers.map { ($0, false) }
        let windows = entries + remotes.map { window, open in
            WindowEntry(id: window.id, name: window.title, isOpen: open, source: WindowSource(host: window.host, originWindow: window.origin))
        }
        try encoder.encode(WindowsIndex(frontmost: frontmost, windows: windows))
            .write(to: Self.indexURL(stateDirectory: stateDirectory), options: .atomic)
    }

    public func entry(_ id: UUID) -> WindowEntry? { entries.first { $0.id == id } }

    public var openIDs: [UUID] { entries.filter(\.isOpen).map(\.id) }

    /// launchIDs are the local windows a launch opens: the open set, else the frontmost, else the first, so agterm-win never
    /// starts windowless.
    public var launchIDs: [UUID] { launchIDs(serversOpening: false) }

    /// launchIDs(serversOpening:) skips the fallback while a server window opens, as a Mac falls back only when its open
    /// set, remote windows included, is empty.
    public func launchIDs(serversOpening: Bool) -> [UUID] {
        let open = openIDs
        if !open.isEmpty || serversOpening { return open }
        if let frontmost, entry(frontmost) != nil { return [frontmost] }
        return entries.first.map { [$0.id] } ?? []
    }

    /// add appends a window named `name`, or "window N" after the last such number in use, open.
    @discardableResult
    public mutating func add(name: String? = nil) -> WindowEntry {
        let given = name.map(TerminalText.sanitized)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let numbers = entries.compactMap { entry -> Int? in
            guard WindowInfo.isAutoName(entry.name) else { return nil }
            return Int(entry.name.split(separator: " ")[1])
        }
        let entry = WindowEntry(id: UUID(), name: given.flatMap { $0.isEmpty ? nil : $0 } ?? "window \((numbers.max() ?? 0) + 1)",
                                isOpen: true)
        entries.append(entry)
        frontmost = entry.id
        return entry
    }

    public mutating func setOpen(_ id: UUID, _ open: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].isOpen = open
    }

    /// setServerOpen records whether server window `window` is open, for the next launch.
    public mutating func setServerOpen(_ window: ServerWindow, _ open: Bool) {
        forgetServer(window)
        if open { servers.append(window) } else if window.origin != nil { closedServers.append(window) }
    }

    /// forgetServer drops `window`, open or closed, as a remote `remote.properties` no longer defines.
    public mutating func forgetServer(_ window: ServerWindow) {
        servers.removeAll { $0.id == window.id }
        closedServers.removeAll { $0.id == window.id }
    }

    /// rename takes the name as `window.rename` does: sanitized, and refused when blank.
    public mutating func rename(_ id: UUID, to name: String) -> Bool {
        let trimmed = TerminalText.sanitized(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[index].name = trimmed
        return true
    }

    /// setTint tints a local window; a server window's tint is its server's.
    public mutating func setTint(_ id: UUID, _ tint: SidebarTint?) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].tint = tint
    }

    public var canRemove: Bool { entries.count > 1 }

    /// remove deletes a window's entry, never the last one.
    public mutating func remove(_ id: UUID) -> Bool {
        guard canRemove, let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries.remove(at: index)
        if frontmost == id { frontmost = nil }
        return true
    }

    /// step is the next or previous of the open `order` from `current`, wrapping; nil below two, as a Mac's window
    /// navigation skips closed windows.
    public static func step(_ order: [UUID], from current: UUID?, _ direction: WorkspaceNavigation) -> UUID? {
        guard order.count > 1, let current, let index = order.firstIndex(of: current) else { return nil }
        let offset = direction == .next ? 1 : -1
        return order[((index + offset) % order.count + order.count) % order.count]
    }
}

/// NativeWindowLibrary is what the `window.*` commands manage: the library's windows and the server windows.
@MainActor
public protocol NativeWindowLibrary {
    func windowNew(name: String?, minimized: Bool) -> ControlResponse
    func windowList() -> ControlResponse
    func windowSelect(_ target: String?) -> ControlResponse
    func windowGo(direction: WorkspaceNavigation) -> ControlResponse
    func windowClose(_ target: String?) -> ControlResponse
    func windowRename(_ target: String?, name: String) -> ControlResponse
    func windowDelete(_ target: String?) -> ControlResponse
    func windowResize(_ target: String?, width: Int, height: Int) -> ControlResponse
    func windowMove(_ target: String?, x: Int, y: Int, display: Int?) -> ControlResponse
    func windowZoom(_ target: String?) -> ControlResponse
    func windowMinimize(_ target: String?, mode: ControlToggleMode) -> ControlResponse
    func setWindowTint(_ target: String?, update: ControlTintUpdate) async -> ControlResponse
    func windowNew(name: String?, minimized: Bool, tint: SidebarTint) -> ControlResponse
}
