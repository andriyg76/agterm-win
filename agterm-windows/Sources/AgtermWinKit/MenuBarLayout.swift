/// MenuBarLayout is the agwinterm-style menu row in the title bar: Session, Edit, View, Navigate, Window, Help.
public enum MenuBarLayout: Sendable {
    public static var titles: [String] {
        ["session", "edit", "view", "navigate", "window", "help"].map { L10n.t("menuBar.\($0)") }
    }

    /// overflow is the index of the "…" tab that holds the menus a narrow bar has no room for, as VS Code's does.
    public static let overflow = titles.count

    /// minimumTitle keeps a stretch of the bar, in unscaled pixels, for the session's name and for dragging the window.
    static let minimumTitle: Int32 = 120

    public static func title(_ index: Int) -> String { titles.indices.contains(index) ? titles[index] : "…" }

    /// measure is a label's text width in pixels at a DPI, in the strip's own font; the app sets it, so a language
    /// with longer names gets the room its tabs take. Host-free tests keep the estimate.
    nonisolated(unsafe) public static var measure: ((String, UInt32) -> Int32)?

    /// Each label's width in client pixels at `dpi`, including padding (agwinterm: text + 20).
    public static func labelWidth(_ title: String, dpi: UInt32) -> Int32 {
        if let measure { return measure(title, dpi) + scaled(20, dpi) }
        return estimatedWidth(title, dpi: dpi)
    }

    /// estimatedWidth is 7 px a character at 13 px Segoe UI, plus 20 px padding.
    static func estimatedWidth(_ title: String, dpi: UInt32) -> Int32 { scaled(Int32(title.count * 7 + 20), dpi) }

    static func scaled(_ value: Int32, _ dpi: UInt32) -> Int32 { Int32((Int64(value) * Int64(dpi) + 48) / 96) }

    /// menuSpans lays out tabs from `origin`, leaving `minimumTitle` before `limit`; the tabs past that go into the
    /// `overflow` tab, which ends the row.
    public static func menuSpans(origin: Int32, limit: Int32, dpi: UInt32) -> [(index: Int, span: TitleBar.Span)] {
        let gap = estimatedWidth(" ", dpi: dpi) / 5
        let end = limit - Int32((Int64(minimumTitle) * Int64(dpi) + 48) / 96)
        func row(_ count: Int) -> [(index: Int, span: TitleBar.Span)] {
            var x = origin
            return (titles.indices.prefix(count).map { $0 } + (count < titles.count ? [overflow] : [])).map { index in
                let width = labelWidth(title(index), dpi: dpi)
                defer { x += width + gap }
                return (index, TitleBar.Span(left: x, right: x + width))
            }
        }
        for count in stride(from: titles.count, through: 0, by: -1) {
            let spans = row(count)
            if (spans.last?.span.right ?? origin) <= end { return spans }
        }
        return []
    }

    /// hidden are the menus the `overflow` tab holds in a row laid out as `spans`.
    public static func hidden(in spans: [(index: Int, span: TitleBar.Span)]) -> [Int] {
        let shown = Set(spans.map(\.index))
        return shown.contains(overflow) ? titles.indices.filter { !shown.contains($0) } : []
    }
}
