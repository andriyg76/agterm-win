import Foundation
import agtermCore

/// WindowBook is agterm-win's library of local windows, `windows.json` in a Mac's index format: the windows in order with
/// their names and whether each is open, and the frontmost one. Each window's tree is `windows/<id>.json`. A state
/// directory from before named windows has no index, and its one window, `LocalWindow.id`, becomes "window 1".
/// A server's window is one per `remotes.conf` remote; `servers` are those open at the last quit, kept as Mac remote
/// entries so a launch reopens them as a Mac reopens its remote windows.
public struct WindowBook: Equatable, Sendable {
    public private(set) var entries: [WindowEntry]
    public var frontmost: UUID?
    public private(set) var servers: [String]
    /// closedServers are a Live sessions host's closed windows, which stay listed as a Mac's library keeps them; a closed
    /// agterm-server window is not kept, since every remote lists one anyway.
    public private(set) var closedServers: [String]
    /// serverNames are the names of server windows mirroring a Live sessions host's window, as `WindowLibrary.newRemoteWindow`
    /// names them, keyed by `NativeControl.serverKey`.
    public private(set) var serverNames: [String: String]
    /// exposedServers are the server windows shown to other hosts (#763), which they open through this one; a server
    /// window starts hidden.
    public private(set) var exposedServers: Set<String>
    /// serverTints are the server windows' tints, this PC's own (#847): kept while the window is listed, so a restored
    /// window keeps its tint and a closed agterm-server window drops it.
    public private(set) var serverTints: [String: SidebarTint]

    public init(entries: [WindowEntry], frontmost: UUID? = nil, servers: [String] = [], closedServers: [String] = [],
                serverNames: [String: String] = [:], exposedServers: Set<String> = [], serverTints: [String: SidebarTint] = [:]) {
        self.entries = entries
        self.frontmost = frontmost
        self.servers = servers
        self.closedServers = closedServers
        self.serverNames = serverNames
        self.exposedServers = exposedServers
        self.serverTints = serverTints
    }

    /// liveWindows are the keys of every Live sessions host window this library knows, open or closed.
    public var liveWindows: [String] { servers.filter { NativeControl.serverParts($0).origin != nil } + closedServers }

    public static func indexURL(stateDirectory: URL) -> URL { stateDirectory.appendingPathComponent("windows.json") }

    /// load reads the index; one that is missing, unreadable or names no local window counts as absent. Without one,
    /// "window 1" is open only when it holds sessions (`LocalWindow.file`, or `legacySessions` a build before workspaces
    /// kept in `native.json`); an empty one opens only as `launchIDs`' fallback, so a starting server window keeps it shut.
    public static func load(stateDirectory: URL, legacySessions: Bool = false) -> WindowBook {
        let held = legacySessions || FileManager.default.fileExists(atPath: LocalWindow.file(stateDirectory: stateDirectory).path)
        if let data = try? Data(contentsOf: indexURL(stateDirectory: stateDirectory)),
           let index = try? JSONDecoder().decode(WindowsIndex.self, from: data), index.version == WindowsIndex.currentVersion {
            let locals = index.windows.filter { $0.source == nil }
            var names: [String: String] = [:], servers: [String] = [], closed: [String] = [], exposed: Set<String> = []
            var tints: [String: SidebarTint] = [:]
            for entry in index.windows {
                guard let source = entry.source else { continue }
                let key = NativeControl.serverKey(source.host, origin: source.originWindow)
                if entry.exposed == true { exposed.insert(key) }
                if source.originWindow != nil { names[key] = entry.name }
                if entry.isOpen { servers.append(key) } else if source.originWindow != nil { closed.append(key) } else { continue }
                tints[key] = entry.tint
            }
            if !locals.isEmpty {
                return WindowBook(entries: locals, frontmost: index.frontmost, servers: servers, closedServers: closed, serverNames: names,
                                  exposedServers: exposed, serverTints: tints)
            }
            return WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: held)], frontmost: LocalWindow.id,
                              servers: servers, closedServers: closed, serverNames: names, exposedServers: exposed,
                              serverTints: tints)
        }
        return WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: held)], frontmost: LocalWindow.id)
    }

    public func save(stateDirectory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        let remotes = (servers.map { ($0, true) } + closedServers.map { ($0, false) }).map { key, open in
            let parts = NativeControl.serverParts(key)
            return WindowEntry(id: NativeControl.remoteWindowID(key), name: serverNames[key] ?? key, isOpen: open,
                               source: WindowSource(host: parts.name, originWindow: parts.origin), tint: serverTints[key],
                               exposed: exposedServers.contains(key) ? true : nil)
        }
        try encoder.encode(WindowsIndex(frontmost: frontmost, windows: entries + remotes))
            .writeAtomically(to: Self.indexURL(stateDirectory: stateDirectory))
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

    /// setServerOpen records whether `name`'s server window is open, for the next launch.
    public mutating func setServerOpen(_ name: String, _ open: Bool) {
        let tint = serverTints[name]
        forgetServer(name)
        if open { servers.append(name) } else if NativeControl.serverParts(name).origin != nil { closedServers.append(name) } else { return }
        serverTints[name] = tint
    }

    /// forgetServer drops server window `name`, open or closed, as for a remote `remotes.conf` no longer defines.
    public mutating func forgetServer(_ name: String) {
        servers.removeAll { $0 == name }
        closedServers.removeAll { $0 == name }
        serverTints[name] = nil
    }

    /// setServerTint tints listed server window `key`; an unlisted one has nowhere to keep it.
    public mutating func setServerTint(_ key: String, _ tint: SidebarTint?) {
        guard servers.contains(key) || closedServers.contains(key) else { return }
        serverTints[key] = tint
    }

    /// setServerName names a server window mirroring a Live sessions host's window: the host and that window's name.
    public mutating func setServerName(_ key: String, origin name: String) {
        let parts = NativeControl.serverParts(key)
        guard let origin = parts.origin else { return }
        serverNames[key] = TerminalText.sanitized("\(parts.name) · \(name.isEmpty ? String(origin.uuidString.prefix(8)).lowercased() : name)")
    }

    /// rename takes the name as `window.rename` does: sanitized, and refused when blank.
    public mutating func rename(_ id: UUID, to name: String) -> Bool {
        let trimmed = TerminalText.sanitized(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[index].name = trimmed
        return true
    }

    /// isExposed is whether other hosts' GUIs are offered local window `id`: `window.expose`'s choice, else yes.
    public func isExposed(_ id: UUID) -> Bool { entry(id)?.exposed ?? true }

    /// setServerExposed records whether server window `key` is shown to other hosts, which open it through this one.
    public mutating func setServerExposed(_ key: String, _ exposed: Bool) {
        if exposed { exposedServers.insert(key) } else { exposedServers.remove(key) }
    }

    public mutating func setExposed(_ id: UUID, _ exposed: Bool) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].exposed = exposed
    }

    /// setTint tints a local window; `setServerTint` a server window.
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
    func windowClose(_ target: String?) async -> ControlResponse
    func windowRename(_ target: String?, name: String) -> ControlResponse
    func windowDelete(_ target: String?) -> ControlResponse
    func windowResize(_ target: String?, width: Int, height: Int) -> ControlResponse
    func windowMove(_ target: String?, x: Int, y: Int, display: Int?) -> ControlResponse
    func windowZoom(_ target: String?) -> ControlResponse
    func windowMinimize(_ target: String?, mode: ControlToggleMode) -> ControlResponse
    func windowExpose(_ target: String?, mode: ControlToggleMode) -> ControlResponse
    func zmxRelay(_ relay: ControlZmxRelay) -> ControlResponse
    func setWindowTint(_ target: String?, update: ControlTintUpdate) async -> ControlResponse
    func windowNew(name: String?, minimized: Bool, tint: SidebarTint) -> ControlResponse
}
