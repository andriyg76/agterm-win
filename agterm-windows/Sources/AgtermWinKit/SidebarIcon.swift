import agtermCore

/// SidebarIcon is the glyph before a row's name, chosen as a Mac's sidebar chooses its SF Symbol. `filled` stands in for
/// the Mac's filled or heavier variant (a flagged session, a focused workspace), which Segoe MDL2 Assets lacks: the tree
/// draws it on a rounded backing.
public struct SidebarIcon: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case workspace, terminal, splitLeftRight, splitTopBottom, page, remote, remoteDisconnected
    }

    public var shape: Shape
    public var filled: Bool

    public init(_ shape: Shape, filled: Bool = false) {
        self.shape = shape
        self.filled = filled
    }

    /// glyph is the shape's Segoe MDL2 Assets code point; a disconnected cloud is the cloud, drawn dimmed.
    public var glyph: UInt16 {
        switch shape {
        case .workspace: 0xF0E2           // GridView, square.grid.2x2
        case .terminal: 0xE756            // CommandPrompt, terminal
        case .splitLeftRight: 0xE90D      // DockRight, rectangle.split.2x1
        case .splitTopBottom: 0xE90E      // DockBottom, rectangle.split.1x2
        case .page: 0xE8A1                // PreviewLink, list.bullet.rectangle
        case .remote, .remoteDisconnected: 0xE753  // Cloud
        }
    }

    public static func workspace(focused: Bool) -> SidebarIcon { SidebarIcon(.workspace, filled: focused) }

    /// session follows the Mac's `iconForSession`: a page, else a cloud for a remote session (dimmed while its row has a
    /// notice), else a split rectangle on the split's axis, else a terminal. `flagged` is false in the flagged view's
    /// flat layouts, where every row is flagged.
    @MainActor
    public static func session(_ session: Session, flagged: Bool) -> SidebarIcon {
        if session.content == .page { return SidebarIcon(.page, filled: flagged) }
        if session.remoteHost != nil { return SidebarIcon(session.remoteRowNotice != nil ? .remoteDisconnected : .remote, filled: flagged) }
        guard session.hasSplit else { return SidebarIcon(.terminal, filled: flagged) }
        return SidebarIcon(session.splitAxis == .topBottom ? .splitTopBottom : .splitLeftRight, filled: flagged)
    }
}
