import agtermCore

/// WindowMark is what the title bar shows for the window itself, left of the sidebar toggle: the name you gave it and its
/// `window.tint`. A tint on the name puts the name in a capsule of the color; any other tint is a dot beside it.
public struct WindowMark: Equatable, Sendable {
    public var tint: SidebarTint?
    public var name: String?

    /// init is nil when there is nothing to show: no shown name and no tint.
    public init?(tint: SidebarTint?, name: String?) {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        guard tint != nil || name != nil else { return nil }
        self.tint = tint
        self.name = name
    }

    /// capsule is the name drawn inside the tint; an auto-named window has no name to hold one, so it gets the dot.
    public var capsule: Bool { name != nil && tint?.shows(.name) == true }
    public var dot: Bool { tint != nil && !capsule }

    /// paintParts is the painter's code: 0 untinted, 1 a dot, 2 a capsule.
    public var paintParts: Int32 { tint == nil ? 0 : capsule ? 2 : 1 }
}

extension TitleBar {
    /// markSpan is the client strip for the window's mark; empty when there is none.
    public func markSpan(_ mark: WindowMark?) -> Span {
        guard let mark else { return Span(left: appIcon.right, right: appIcon.right) }
        return Span(left: appIcon.right, right: appIcon.right + markWidth(mark))
    }

    /// chromeAnchor is where the sidebar toggle and following chrome begin: after the app icon and the mark.
    public func chromeAnchor(_ mark: WindowMark?) -> Int32 {
        markSpan(mark).right
    }

    // an estimate the painter fits the measured text into, ellipsizing what does not fit
    private func markWidth(_ mark: WindowMark) -> Int32 {
        let gap = actionWidth / 4
        let scaled = { (value: Int32) in Int32((Int64(value) * Int64(dpi) + 48) / 96) }
        let text = mark.name.map { scaled(Int32(7 * min($0.count, 20))) } ?? 0
        let dot = mark.dot ? actionWidth * 14 / 40 : 0
        let padding = mark.capsule ? scaled(16) : 0
        return gap + dot + (mark.name != nil && mark.dot ? gap / 2 : 0) + padding + text + gap
    }
}
