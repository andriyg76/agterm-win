import Foundation
import agtermCore

/// SidebarMeasure measures sidebar text in 96-DPI units: the app through DirectWrite, tests with a fixed advance.
public protocol SidebarMeasure {
    func lineHeight(size: Double) -> Double
    func width(_ text: SidebarLayout.Text, size: Double) -> Double
}

/// SidebarLayout places every shown sidebar entry and its parts, in 96-DPI units from the sidebar's top left, and is the
/// one answer to heights, the scroll range, hits and clipping (#720). An entry is a Mac's row: the plain row, plus one
/// info line when there is one (`SidebarInfoMetrics`).
public struct SidebarLayout: Equatable {
    public enum Text: Equatable {
        case name(String)
        case info(SidebarInfoLine)
        case glyph(String)
    }

    /// Node is one sidebar row as the window's model has it.
    public struct Node: Equatable {
        public var id: UUID
        public var title: String
        public var isWorkspace: Bool
        public var expanded: Bool
        public var info: SidebarInfoLine?
        public var glyph: String?
        public var icon: Bool
        public var progress: Bool
        public var children: [Node]

        public init(id: UUID, title: String, isWorkspace: Bool = false, expanded: Bool = true, info: SidebarInfoLine? = nil,
                    glyph: String? = nil, icon: Bool = false, progress: Bool = false, children: [Node] = []) {
            self.id = id
            self.title = title
            self.isWorkspace = isWorkspace
            self.expanded = expanded
            self.info = info
            self.glyph = glyph
            self.icon = icon
            self.progress = progress
            self.children = children
        }
    }

    public struct Metrics: Equatable {
        public var fontSize: Double
        public var density: SidebarDensity
        public var width: Double
        public var icons: Bool
        public var chevrons: Bool
        /// addSession gives each workspace its hover "+" (`InterfaceElement.workspaceAddSession`).
        public var addSession: Bool

        public init(fontSize: Double, density: SidebarDensity, width: Double, icons: Bool = true, chevrons: Bool = true,
                    addSession: Bool = false) {
            self.fontSize = fontSize
            self.density = density
            self.width = width
            self.icons = icons
            self.chevrons = chevrons
            self.addSession = addSession
        }

        static let leading = 4.0, chevronColumn = 16.0, iconSize = 14.0, iconGap = 6.0, trailing = 8.0, progressHeight = 2.0, statusSide = 18.0

        var rowHeight: Double { AppSettings.sidebarRowHeight(fontSize: fontSize, density: density) }
        var infoSize: Double { max(9, fontSize - 1.5) }
    }

    public struct Rect: Equatable {
        public var x, y, width, height: Double
        public var maxX: Double { x + width }
        public var maxY: Double { y + height }
        public func contains(x px: Double, y py: Double) -> Bool { px >= x && px < maxX && py >= y && py < maxY }
    }

    public struct Entry: Equatable {
        public let id: UUID
        public let title: String
        public let isWorkspace: Bool
        public let depth: Int
        public let parent: Int?
        public let hasChildren: Bool
        public let expanded: Bool
        public let frame: Rect
        public let chevron: Rect?
        public let icon: Rect?
        public let name: Rect
        public let info: Rect?
        public let glyph: Rect?
        public let progress: Rect?
        /// add is a workspace's "+", which the view draws over the row's trailing edge while the pointer is on the entry.
        public let add: Rect?
        public let nameClipped: Bool
        public let infoClipped: Bool

        /// tipped is whether hovering the entry shows its full text: only when some of it is drawn cut short (#719).
        public var tipped: Bool { nameClipped || infoClipped }
    }

    public enum Part: Equatable { case chevron, icon, name, info, glyph, add, row }

    public struct Hit: Equatable {
        public let index: Int
        public let part: Part

        public init(index: Int, part: Part) {
            self.index = index
            self.part = part
        }
    }

    /// Click is what a click on an entry does, as a Mac's sidebar answers one (`WorkspaceSidebar+ContextMenu`'s
    /// `handleSingleClick` and `handleDoubleClick`).
    public enum Click: Equatable {
        /// fold folds or unfolds the entry at once.
        case fold
        /// foldLater puts the keyboard on a workspace and folds it once a double click can no longer follow, so the
        /// double click, which folds, folds it once.
        case foldLater
        /// caret puts the keyboard on a workspace.
        case caret
        /// select selects a session, or marks it with Ctrl or Shift.
        case select
    }

    /// click answers a click on `part` of an entry, `double` for a double click's second press. The chevron and a
    /// workspace's icon fold at once, and a double click folds whatever has entries under it; a single click elsewhere on
    /// a workspace folds it after the double-click time while `rowClickExpands` (a Mac's
    /// `AppSettings.workspaceRowClickExpands`), else only takes the keyboard.
    public static func click(_ part: Part, double: Bool, isWorkspace: Bool, hasChildren: Bool, rowClickExpands: Bool) -> Click {
        if part == .chevron || (isWorkspace && hasChildren && part == .icon) || (double && hasChildren) { return .fold }
        guard isWorkspace else { return .select }
        return rowClickExpands && hasChildren && !double ? .foldLater : .caret
    }

    public enum Zone: Equatable { case before, on, after }

    /// Anchor is where the view's top is, by entry, so a re-layout keeps what the user sees in place.
    public struct Anchor: Equatable {
        public let id: UUID
        public let delta: Double
    }

    public enum Key: Equatable { case up, down, home, end, pageUp, pageDown, left, right }

    public enum Move: Equatable {
        case caret(Int)
        case fold(Int, expanded: Bool)
        case none
    }

    public let metrics: Metrics
    public let entries: [Entry]
    public let contentHeight: Double

    public init(_ roots: [Node], metrics: Metrics, measure: some SidebarMeasure) {
        self.metrics = metrics
        var entries: [Entry] = []
        var top = 0.0
        let row = metrics.rowHeight
        let nameLine = measure.lineHeight(size: metrics.fontSize)
        let infoLine = measure.lineHeight(size: metrics.infoSize)
        let spacing = metrics.density.infoLineSpacing
        func place(_ node: Node, depth: Int, parent: Int?) {
            let height = row + (node.info == nil ? 0 : infoLine)
            let column = Metrics.leading + Double(depth) * metrics.density.indentPerLevel
            let middle = top + row / 2
            let hasChildren = !node.children.isEmpty
            let chevron = hasChildren && (metrics.chevrons || !node.isWorkspace)
                ? Rect(x: column, y: middle - Metrics.chevronColumn / 2, width: Metrics.chevronColumn, height: Metrics.chevronColumn) : nil
            var left = column + Metrics.chevronColumn
            var icon: Rect?
            if metrics.icons {
                if node.icon { icon = Rect(x: left, y: middle - Metrics.iconSize / 2, width: Metrics.iconSize, height: Metrics.iconSize) }
                left += Metrics.iconSize + Metrics.iconGap
            }
            var right = metrics.width - Metrics.trailing
            var glyph: Rect?
            if let mark = node.glyph, !mark.isEmpty {
                // a lone shape draws as the Mac's symbol, a statusSide square
                let width = max(measure.width(.glyph(mark), size: metrics.fontSize), mark.count == 1 ? Metrics.statusSide : 0)
                glyph = Rect(x: right - width, y: middle - nameLine / 2, width: width, height: nameLine)
                right -= width + Metrics.trailing / 2
            }
            let textWidth = max(0, right - left)
            let name = Rect(x: left, y: middle - nameLine / 2, width: textWidth, height: nameLine)
            let info = node.info.map { _ in Rect(x: left, y: top + row - spacing, width: textWidth, height: infoLine) }
            let progress = node.progress && !node.isWorkspace
                ? Rect(x: left, y: top + height - 1 - Metrics.progressHeight, width: max(0, metrics.width - Metrics.trailing - left),
                       height: Metrics.progressHeight) : nil
            // flush with the status column, left of the workspace's own mark as on a Mac (name | + | status | badge)
            let add = node.isWorkspace && metrics.addSession
                ? Rect(x: right - Metrics.statusSide, y: middle - Metrics.statusSide / 2, width: Metrics.statusSide, height: Metrics.statusSide)
                : nil
            let index = entries.count
            entries.append(Entry(
                id: node.id, title: node.title, isWorkspace: node.isWorkspace, depth: depth, parent: parent, hasChildren: hasChildren,
                expanded: node.expanded, frame: Rect(x: 0, y: top, width: metrics.width, height: height), chevron: chevron, icon: icon,
                name: name, info: info, glyph: glyph, progress: progress, add: add,
                nameClipped: measure.width(.name(node.title), size: metrics.fontSize) > textWidth,
                infoClipped: node.info.map { measure.width(.info($0), size: metrics.infoSize) > textWidth } ?? false))
            top += height
            if node.expanded { node.children.forEach { place($0, depth: depth + 1, parent: index) } }
        }
        roots.forEach { place($0, depth: 0, parent: nil) }
        self.entries = entries
        contentHeight = top
    }

    // MARK: - hits

    /// index is the entry under `y` in content coordinates, nil past either end.
    public func index(atY y: Double) -> Int? {
        var low = 0, high = entries.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let frame = entries[mid].frame
            if y < frame.y { high = mid - 1 } else if y >= frame.maxY { low = mid + 1 } else { return mid }
        }
        return nil
    }

    public func hit(x: Double, y: Double) -> Hit? {
        guard let index = index(atY: y) else { return nil }
        let entry = entries[index]
        let parts: [(Rect?, Part)] = [(entry.add, .add), (entry.chevron, .chevron), (entry.icon, .icon), (entry.glyph, .glyph),
                                      (entry.info, .info), (entry.name, .name)]
        let part = parts.first { $0.0?.contains(x: x, y: y) == true }?.1 ?? .row
        return Hit(index: index, part: part)
    }

    /// drop is where a dragged entry lands over `y`: under a third of the entry before it, the middle third on it, the
    /// rest after it, as the TreeView's drag took it.
    public func drop(atY y: Double) -> (index: Int, zone: Zone)? {
        guard let index = index(atY: y) else { return nil }
        let frame = entries[index].frame
        let at = (y - frame.y) / frame.height
        return (index, at < 1.0 / 3 ? .before : at < 2.0 / 3 ? .on : .after)
    }

    // MARK: - scrolling

    public func clamp(_ offset: Double, viewport: Double) -> Double {
        min(max(0, offset), max(0, contentHeight - viewport))
    }

    public func anchor(at offset: Double) -> Anchor? {
        index(atY: offset).map { Anchor(id: entries[$0].id, delta: offset - entries[$0].frame.y) }
    }

    /// offset puts `anchor`'s entry back where it was; an entry that is gone keeps `fallback`, clamped.
    public func offset(for anchor: Anchor?, fallback: Double, viewport: Double) -> Double {
        guard let anchor, let entry = entries.first(where: { $0.id == anchor.id }) else { return clamp(fallback, viewport: viewport) }
        return clamp(entry.frame.y + min(anchor.delta, entry.frame.height), viewport: viewport)
    }

    /// offset scrolls as little as needed to show all of entry `index`.
    public func offset(revealing index: Int, from offset: Double, viewport: Double) -> Double {
        guard entries.indices.contains(index) else { return clamp(offset, viewport: viewport) }
        let frame = entries[index].frame
        if frame.y < offset { return clamp(frame.y, viewport: viewport) }
        if frame.maxY > offset + viewport { return clamp(frame.maxY - viewport, viewport: viewport) }
        return clamp(offset, viewport: viewport)
    }

    // MARK: - keyboard

    /// move is what `key` does with the caret on entry `caret` (nil: none yet), as a TreeView's keys do.
    public func move(from caret: Int?, _ key: Key, viewport: Double) -> Move {
        guard !entries.isEmpty else { return .none }
        guard let caret, entries.indices.contains(caret) else { return .caret(0) }
        let entry = entries[caret]
        switch key {
        case .up: return caret > 0 ? .caret(caret - 1) : .none
        case .down: return caret < entries.count - 1 ? .caret(caret + 1) : .none
        case .home: return caret != 0 ? .caret(0) : .none
        case .end: return caret != entries.count - 1 ? .caret(entries.count - 1) : .none
        case .pageUp: return index(atY: max(0, entry.frame.y - viewport)).map { $0 == caret ? .none : .caret($0) } ?? .caret(0)
        case .pageDown:
            let last = entries.count - 1
            return index(atY: min(contentHeight - 1, entry.frame.maxY - 1 + viewport)).map { $0 == caret ? .none : .caret($0) } ?? .caret(last)
        case .left:
            if entry.hasChildren, entry.expanded { return .fold(caret, expanded: false) }
            return entry.parent.map { .caret($0) } ?? .none
        case .right:
            if entry.hasChildren, !entry.expanded { return .fold(caret, expanded: true) }
            if entry.hasChildren { return .caret(caret + 1) }
            return .none
        }
    }

    /// match is the next entry after `caret`, wrapping, whose title starts with `prefix`, ignoring case: the TreeView's
    /// type-ahead search.
    public func match(_ prefix: String, after caret: Int?) -> Int? {
        guard !prefix.isEmpty, !entries.isEmpty else { return nil }
        let start = caret.map { $0 + 1 } ?? 0
        for step in 0..<entries.count {
            let index = (start + step) % entries.count
            if entries[index].title.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil { return index }
        }
        return nil
    }
}
