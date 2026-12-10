/// MenuBarLayout is the agwinterm-style menu row in the title bar: File, Edit, View, Navigate, Help.
public enum MenuBarLayout: Sendable {
    public static var titles: [String] { ["file", "edit", "view", "navigate", "help"].map { L10n.t("menuBar.\($0)") } }

    /// measure is a label's text width in pixels at a DPI, in the strip's font; the app sets it, host-free tests keep the
    /// estimate, which is too coarse for every language's tabs to fit.
    nonisolated(unsafe) public static var measure: ((String, UInt32) -> Int32)?

    /// Each label's width in client pixels at `dpi`, including padding (agwinterm: text + 20).
    public static func labelWidth(_ title: String, dpi: UInt32) -> Int32 {
        let scaled = { (v: Int32) in Int32((Int64(v) * Int64(dpi) + 48) / 96) }
        if let measure { return measure(title, dpi) + scaled(20) }
        // 7 px per character at 13px Segoe UI
        return scaled(Int32(title.count * 7 + 20))
    }

  /// menuSpans lays out tabs starting at `origin` until `limit`, dropping labels that would reach the right group.
    public static func menuSpans(origin: Int32, limit: Int32, dpi: UInt32) -> [(index: Int, span: TitleBar.Span)] {
        var spans: [(Int, TitleBar.Span)] = []
        var x = origin
        let gap = labelWidth(" ", dpi: dpi) / 5
        for (index, title) in titles.enumerated() {
            let width = labelWidth(title, dpi: dpi)
            if x + width > limit { break }
            spans.append((index, TitleBar.Span(left: x, right: x + width)))
            x += width + gap
        }
        return spans
    }
}