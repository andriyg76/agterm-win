import AgtermWinKit
import WinSDK

/// AskPanelRows lays out and paints an app dialog's form rows (`AppDialog.Row`) in the terminal-style panel: a label
/// column, then a choice's options side by side or a long list as `‹ name ›`, or a check box with its detail. The panel
/// keeps the rows' values and keyboard in its `AppDialogRun`.
@MainActor
struct AskPanelRows {
    /// Metrics are the panel's measures: a cell, a line, the GUI look or the terminal one, and a text's width.
    struct Metrics {
        let cell: Int32
        let lineHeight: Int32
        let gui: Bool
        let width: (String) -> Int32
    }

    struct Item {
        var index: Int
        var frame: RECT
        var label: RECT
        /// parts are a choice's options, or a list's back and forward halves
        var parts: [RECT]
        var detail: RECT?
    }

    private(set) var items: [Item] = []

    private static func glyph(_ on: Bool, gui: Bool) -> String { gui ? (on ? "☑" : "☐") : (on ? "[x]" : "[ ]") }

    private static func columns(_ rows: [AppDialog.Row], _ metrics: Metrics) -> (label: Int32, option: Int32, check: Int32, detail: Int32) {
        var label: Int32 = 0, option: Int32 = 0, check: Int32 = 0, detail: Int32 = 0
        for row in rows {
            switch row.kind {
            case .segments, .list:
                label = max(label, metrics.width(row.label))
                for name in row.options { option = max(option, metrics.width(row.kind == .list ? "‹ \(name) ›" : name)) }
            case .check:
                check = max(check, metrics.width(glyph(true, gui: metrics.gui) + " " + row.label))
                detail = max(detail, metrics.width(row.detail ?? ""))
            }
        }
        return (label + metrics.cell * 2, option + metrics.cell * 2, check + metrics.cell * 2, detail)
    }

    /// width is how wide the rows would like the panel's content to be.
    static func width(_ rows: [AppDialog.Row], _ metrics: Metrics) -> Int32 {
        let columns = columns(rows, metrics)
        let segments = rows.filter { $0.kind == .segments }.map { Int32($0.options.count) }.max() ?? 1
        let choice = columns.label + max(columns.option * segments, rows.contains { $0.kind == .list } ? columns.option : 0)
        return max(choice, columns.check + columns.detail)
    }

    /// layout places the rows from `top` across `width` and returns their bottom.
    mutating func layout(_ rows: [AppDialog.Row], x: Int32, top: Int32, width: Int32, _ metrics: Metrics) -> Int32 {
        let columns = Self.columns(rows, metrics)
        items = []
        var y = top
        for (index, row) in rows.enumerated() {
            if index > 0 { y += row.kind == .check ? metrics.cell / 2 : metrics.cell }
            let height = metrics.lineHeight + (row.kind == .check ? 0 : metrics.cell)
            let frame = RECT(left: x, top: y, right: x + width, bottom: y + height)
            switch row.kind {
            case .segments, .list:
                let label = RECT(left: x, top: y, right: x + columns.label, bottom: y + height)
                let area = width - columns.label
                let count = Int32(row.kind == .list ? 2 : max(row.options.count, 1))
                let parts = (0..<count).map { part in
                    RECT(left: x + columns.label + area * part / count, top: y, right: x + columns.label + area * (part + 1) / count, bottom: y + height)
                }
                items.append(Item(index: index, frame: frame, label: label, parts: parts))
            case .check:
                let label = RECT(left: x, top: y, right: x + min(columns.check, width), bottom: y + height)
                let detail = RECT(left: label.right, top: y, right: x + width, bottom: y + height)
                items.append(Item(index: index, frame: frame, label: label, parts: [frame], detail: detail))
            }
            y += height
        }
        return y
    }

    /// Colors are what the panel paints with.
    struct Colors {
        let foreground: UInt32
        let dim: UInt32
        let accent: UInt32
        let accentText: UInt32
        let focus: UInt32
        let field: UInt32
    }

    func paint(_ state: DialogRows, colors: Colors, gui: Bool, fill: (RECT, UInt32) -> Void,
               text: (String, RECT, UInt32, UINT) -> Void) {
        let center = UINT(DT_CENTER) | UINT(DT_VCENTER) | UINT(DT_SINGLELINE) | UINT(DT_NOPREFIX) | UINT(DT_END_ELLIPSIS)
        let left = UINT(DT_LEFT) | UINT(DT_VCENTER) | UINT(DT_SINGLELINE) | UINT(DT_NOPREFIX) | UINT(DT_END_ELLIPSIS)
        for item in items where state.rows.indices.contains(item.index) && !state.rows[item.index].hidden {
            let row = state.rows[item.index]
            if state.focus == item.index { fill(item.frame, colors.focus) }
            let textColor = row.enabled ? colors.foreground : colors.dim
            switch row.kind {
            case .segments:
                text(row.label, item.label, textColor, left)
                for (option, part) in item.parts.enumerated() where row.options.indices.contains(option) {
                    let on = row.value == option
                    var inner = part
                    if gui { InflateRect(&inner, -1, -2) }
                    fill(inner, on ? colors.accent : colors.field)
                    let label = gui || !on ? row.options[option] : "[\(row.options[option])]"
                    text(label, inner, on ? colors.accentText : textColor, center)
                }
            case .list:
                text(row.label, item.label, textColor, left)
                var box = RECT(left: item.parts[0].left, top: item.frame.top, right: item.parts[1].right, bottom: item.frame.bottom)
                if gui { InflateRect(&box, -1, -2) }
                fill(box, colors.field)
                let name = row.options.indices.contains(row.value) ? row.options[row.value] : ""
                text("‹ \(name) ›", box, textColor, center)
            case .check:
                text(Self.glyph(row.checked, gui: gui) + " " + row.label, item.label, textColor, left)
                if let detail = row.detail, let frame = item.detail { text(detail, frame, colors.dim, left) }
            }
        }
    }

    /// hit is the row a click at `x`, `y` lands on and the value it gives that row, nil off the rows.
    func hit(x: Int32, y: Int32, _ state: DialogRows) -> (index: Int, value: Int)? {
        let point = POINT(x: x, y: y)
        for item in items where state.rows.indices.contains(item.index) && state.rows[item.index].reachable {
            var frame = item.frame
            guard PtInRect(&frame, point) else { continue }
            let row = state.rows[item.index]
            switch row.kind {
            case .check: return (item.index, row.checked ? 0 : 1)
            case .segments:
                guard let part = item.parts.firstIndex(where: { var rect = $0; return PtInRect(&rect, point) }) else { return nil }
                return (item.index, part)
            case .list:
                let count = row.options.count
                guard count > 0 else { return nil }
                let back = { var rect = item.parts[0]; return PtInRect(&rect, point) }()
                return (item.index, ((max(row.value, 0) + (back ? -1 : 1)) % count + count) % count)
            }
        }
        return nil
    }
}
