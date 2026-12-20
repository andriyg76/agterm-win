import agtermCore

/// SidebarIcon is the glyph before a row's name, chosen as a Mac's sidebar chooses its SF Symbol. `filled` stands in for
/// the Mac's filled or heavier variant (a flagged session, a focused workspace), which Segoe MDL2 Assets lacks: the tree
/// draws it on a rounded backing.
public struct SidebarIcon: Equatable, Sendable {
    public enum Shape: Equatable, Sendable {
        case workspace, terminal, splitLeftRight, splitTopBottom, page, remote, relayed
    }

    public var shape: Shape
    public var filled: Bool
    /// bold is a split remote or relayed session's heavier stroke, as the Mac's bold weight.
    public var bold: Bool
    /// state is how a remote or relayed cloud is drawn, nil for any other shape.
    public var state: RemoteRowState?

    public init(_ shape: Shape, filled: Bool = false, bold: Bool = false, state: RemoteRowState? = nil) {
        self.shape = shape
        self.filled = filled
        self.bold = bold
        self.state = state
    }

    /// glyph is the shape's Segoe MDL2 Assets code point; a relayed session draws the cloud twice.
    public var glyph: UInt16 {
        switch shape {
        case .workspace: 0xF0E2           // GridView, square.grid.2x2
        case .terminal: 0xE756            // CommandPrompt, terminal
        case .splitLeftRight: 0xE90D      // DockRight, rectangle.split.2x1
        case .splitTopBottom: 0xE90E      // DockBottom, rectangle.split.1x2
        case .page: 0xE8A1                // PreviewLink, list.bullet.rectangle
        case .remote, .relayed: 0xE753    // Cloud
        }
    }

    /// dimmed and slashed are the cloud's state as drawn: connecting and ended dim it, offline also slashes it.
    public var dimmed: Bool { state != nil && state != .attached }
    public var slashed: Bool { state == .offline }

    public static func workspace(focused: Bool) -> SidebarIcon { SidebarIcon(.workspace, filled: focused) }

    /// session follows the Mac's `iconForSession`: a page, else a twin cloud for a relayed session and a cloud for a
    /// remote one, the kind fixing the shape and the state only its look, else a split rectangle on the split's axis,
    /// else a terminal. `flagged` is false in the flagged view's flat layouts, where every row is flagged.
    @MainActor
    public static func session(_ session: Session, in store: AppStore, flagged: Bool) -> SidebarIcon {
        if session.content == .page { return SidebarIcon(.page, filled: flagged) }
        if let state = store.remoteRowState(of: session) {
            return SidebarIcon(session.relayWindow != nil ? .relayed : .remote, filled: flagged, bold: session.hasSplit, state: state)
        }
        guard session.hasSplit else { return SidebarIcon(.terminal, filled: flagged) }
        return SidebarIcon(session.splitAxis == .topBottom ? .splitTopBottom : .splitLeftRight, filled: flagged)
    }
}
