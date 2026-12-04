import Foundation

/// SidebarReconcile is how a host's sidebar takes a new model, as the Mac's `WorkspaceSidebar.reconcile` does:
/// a change of shape (a row added, removed, moved or folded) rebuilds the control, any other change redraws only
/// the rows whose content changed, in place, so a status or name tick never deletes the row under the pointer.
/// agterm-linux plans moves too (`SidebarSnapshotDiff`); a native tree has no move, and shape changes are user actions.
public enum SidebarReconcile {
    /// A row in display order: `shape` is what places it, `content` what it shows.
    public struct Row<Shape: Equatable & Sendable, Content: Equatable & Sendable>: Equatable, Sendable {
        public var shape: Shape
        public var content: Content

        public init(shape: Shape, content: Content) {
            self.shape = shape
            self.content = content
        }
    }

    public enum Plan: Equatable, Sendable {
        case rebuild
        /// update lists the rows to redraw by index; empty when nothing shown changed.
        case update([Int])
    }

    /// plan compares the rows last rendered (nil before the first build, or after one that failed) with the next ones.
    public static func plan<Shape, Content>(from rendered: [Row<Shape, Content>]?, to next: [Row<Shape, Content>]) -> Plan {
        guard let rendered, rendered.count == next.count, zip(rendered, next).allSatisfy({ $0.shape == $1.shape }) else {
            return .rebuild
        }
        return .update(next.indices.filter { rendered[$0].content != next[$0].content })
    }
}
