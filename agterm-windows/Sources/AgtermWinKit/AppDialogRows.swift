import Foundation

extension AppDialog {
    /// Row is a form row under the message: a choice of a few `segments`, a longer `list` (a drop-down list in the classic
    /// card), or a `check` box with a dim `detail` beside it. `value` is the chosen option's index, -1 for none, or 1 for
    /// a ticked box. A row that is not `enabled` shows its value and cannot change it; a `hidden` one keeps its place in the
    /// layout, so the dialog does not change size, and is neither drawn nor reached.
    public struct Row: Equatable, Sendable, Identifiable {
        public enum Kind: Equatable, Sendable { case segments, list, check }

        public var id: String
        public var kind: Kind
        public var label: String
        public var detail: String?
        public var options: [String]
        public var value: Int
        public var enabled: Bool
        public var hidden: Bool

        public init(id: String, kind: Kind, label: String, detail: String? = nil, options: [String] = [], value: Int = -1,
                    enabled: Bool = true, hidden: Bool = false) {
            self.id = id
            self.kind = kind
            self.label = label
            self.detail = detail
            self.options = options
            self.value = value
            self.enabled = enabled
            self.hidden = hidden
        }

        /// reachable is whether the keyboard, a click or UI Automation can reach the row.
        public var reachable: Bool { enabled && !hidden }

        public var checked: Bool { value == 1 }
    }

    /// Placement is where the dialog stands: centered, or `aside` at the right of the window so what it changes stays in
    /// sight.
    public enum Placement: Equatable, Sendable { case center, aside }
}

/// DialogRows are a shown dialog's rows and which one has the keyboard, `focus` nil while the buttons have it. The terminal
/// panel keeps one; the classic card's controls keep their own.
public struct DialogRows: Equatable, Sendable {
    public private(set) var rows: [AppDialog.Row]
    public private(set) var focus: Int?

    public init(_ rows: [AppDialog.Row], focus id: String? = nil) {
        self.rows = rows
        focus = rows.firstIndex { $0.id == id && $0.reachable } ?? rows.firstIndex(where: \.reachable)
    }

    public enum Key: Equatable, Sendable { case up, down, left, right, space, tab, backTab }

    /// Outcome is what a key did: moved the keyboard, changed the row at an index, or nothing the rows handle, which the
    /// buttons' navigation then takes.
    public enum Outcome: Equatable, Sendable { case moved, changed(Int), unhandled }

    var enabledRows: [Int] { rows.indices.filter { rows[$0].reachable } }

    /// press applies `key`: Up and Down, or Tab and Shift+Tab, move between the enabled rows and past the last onto the
    /// buttons; Left and Right change a choice; Space ticks a box or steps a choice on.
    public mutating func press(_ key: Key) -> Outcome {
        let order = enabledRows
        switch key {
        case .up, .backTab:
            guard let current = focus.flatMap(order.firstIndex) else {
                // from the buttons, Up comes back to the last row; Shift+Tab stays the buttons' own
                guard key == .up, let last = order.last else { return .unhandled }
                focus = last
                return .moved
            }
            if current > 0 { focus = order[current - 1] }
            return .moved
        case .down, .tab:
            guard let current = focus.flatMap(order.firstIndex) else { return .unhandled }
            focus = current + 1 < order.count ? order[current + 1] : nil
            return .moved
        case .left, .right:
            guard let index = focus, rows[index].kind != .check else { return focus == nil ? .unhandled : .moved }
            return step(index, by: key == .right ? 1 : -1)
        case .space:
            guard let index = focus else { return .unhandled }
            if rows[index].kind == .check { return set(index, rows[index].checked ? 0 : 1) }
            return step(index, by: 1, wraps: true)
        }
    }

    /// set gives the row at `index` `value`, as a click does, and moves the keyboard there.
    public mutating func set(_ index: Int, _ value: Int) -> Outcome {
        guard rows.indices.contains(index), rows[index].reachable else { return .unhandled }
        focus = index
        guard rows[index].value != value else { return .moved }
        rows[index].value = value
        return .changed(index)
    }

    /// replace takes `rows`, the same rows as the dialog's code now words or shows them; the keyboard stays on its row, or
    /// moves on to the next one it can reach when that one went.
    public mutating func replace(_ rows: [AppDialog.Row]) {
        self.rows = rows
        guard let current = focus, !(rows.indices.contains(current) && rows[current].reachable) else { return }
        focus = enabledRows.first { $0 > current } ?? enabledRows.last
    }

    /// focusButtons gives the keyboard to the buttons, as a click on one does.
    public mutating func focusButtons() { focus = nil }

    private mutating func step(_ index: Int, by delta: Int, wraps: Bool = false) -> Outcome {
        let count = rows[index].options.count
        guard count > 0 else { return .moved }
        let current = rows[index].value
        var next = current < 0 ? (delta > 0 ? 0 : count - 1) : current + delta
        if wraps { next = (next + count) % count } else { next = min(max(next, 0), count - 1) }
        return set(index, next)
    }

    public var values: [String: Int] { Dictionary(rows.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first }) }
}
