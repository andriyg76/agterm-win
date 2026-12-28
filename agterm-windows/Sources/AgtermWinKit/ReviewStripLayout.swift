/// ReviewStripLayout decides which of a review's buttons the native strip shows and which go behind "…" when the strip
/// is narrow. Submit and Cancel are always shown, and Later and "Not saved, try again" while they are there, so the
/// review can always be ended; the title shrinks first, then the other buttons leave from the right of their group.
/// Widths are the caller's measured pixels at the window's scale.
public enum ReviewStripLayout {
    public enum Button: Equatable, Hashable, Sendable {
        case parts, inbox, notes, hide, fileNote, changes, later, again, cancel, submit

        var pinned: Bool { [.later, .again, .cancel, .submit].contains(self) }
    }

    public struct Item: Equatable, Sendable {
        public let button: Button
        public let width: Double
        public init(_ button: Button, width: Double) {
            self.button = button
            self.width = width
        }
    }

    public struct Result: Equatable, Sendable {
        /// shown are the buttons in the strip, in the order given.
        public let shown: [Button]
        /// overflow are the buttons behind "…", in the order given; "…" is shown only when it is not empty.
        public let overflow: [Button]
        public let titleWidth: Double
    }

    /// layout fits `items` (the buttons present, in strip order) into `width` beside a title that keeps `titleMin` while
    /// any button can make room for it, with "…" taking `more`.
    public static func layout(_ items: [Item], width: Double, titleMin: Double, more: Double) -> Result {
        let pinned = items.filter(\.button.pinned)
        var optional = items.filter { !$0.button.pinned }
        var overflow: [Item] = []
        let used = { (pinned + optional).reduce(0) { $0 + $1.width } + (overflow.isEmpty ? 0 : more) }
        while !optional.isEmpty, width - used() < titleMin {
            overflow.insert(optional.removeLast(), at: 0)
        }
        let shown = Set((pinned + optional).map(\.button))
        return Result(shown: items.map(\.button).filter(shown.contains), overflow: overflow.map(\.button),
                      titleWidth: max(0, width - used()))
    }
}
