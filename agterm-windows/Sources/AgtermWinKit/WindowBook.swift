import Foundation
import agtermCore

/// WindowBook is agterm-win's library of local windows, `windows.json` in a Mac's index format: the windows in order with
/// their names and whether each is open, and the frontmost one. Each window's tree is `windows/<id>.json`. A state
/// directory from before named windows has no index, and its one window, `LocalWindow.id`, becomes "window 1".
/// A server's window is not kept here: it is one per `remote.properties` remote, open while its server is started.
public struct WindowBook: Equatable, Sendable {
    public private(set) var entries: [WindowEntry]
    public var frontmost: UUID?

    public init(entries: [WindowEntry], frontmost: UUID? = nil) {
        self.entries = entries
        self.frontmost = frontmost
    }

    public static func indexURL(stateDirectory: URL) -> URL { stateDirectory.appendingPathComponent("windows.json") }

    /// load reads the index; one that is missing, unreadable or names no local window counts as absent.
    public static func load(stateDirectory: URL) -> WindowBook {
        if let data = try? Data(contentsOf: indexURL(stateDirectory: stateDirectory)),
           let index = try? JSONDecoder().decode(WindowsIndex.self, from: data), index.version == WindowsIndex.currentVersion {
            let locals = index.windows.filter { $0.source == nil }
            if !locals.isEmpty { return WindowBook(entries: locals, frontmost: index.frontmost) }
        }
        return WindowBook(entries: [WindowEntry(id: LocalWindow.id, name: "window 1", isOpen: true)], frontmost: LocalWindow.id)
    }

    public func save(stateDirectory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
        try encoder.encode(WindowsIndex(frontmost: frontmost, windows: entries))
            .write(to: Self.indexURL(stateDirectory: stateDirectory), options: .atomic)
    }

    public func entry(_ id: UUID) -> WindowEntry? { entries.first { $0.id == id } }

    public var openIDs: [UUID] { entries.filter(\.isOpen).map(\.id) }

    /// launchIDs are the windows a launch opens: the open set, else the frontmost, else the first, so agterm-win never
    /// starts windowless.
    public var launchIDs: [UUID] {
        let open = openIDs
        if !open.isEmpty { return open }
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

    /// rename takes the name as `window.rename` does: sanitized, and refused when blank.
    public mutating func rename(_ id: UUID, to name: String) -> Bool {
        let trimmed = TerminalText.sanitized(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = entries.firstIndex(where: { $0.id == id }) else { return false }
        entries[index].name = trimmed
        return true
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
}
