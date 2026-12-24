import Foundation
import agtermCore

/// HudPainter turns the rows agtermCore lays a HUD out in into the bytes one paint of the panel's terminal takes, with the
/// alignment, the spinner and the styling a Mac's native panel (`HudPanelContent`) shows.
public enum HudPainter {
    /// Body is what a panel paints from: it changes only when the panel has to be painted again.
    public struct Body: Equatable, Sendable {
        let columns: Int, rows: Int
        let lines: [[HudMarkdown.Run]]
        let spinner: HudSpinner?
        let foreground: String?
        /// shared puts every row at one offset, as markdown needs; else each row centers by itself.
        let shared: Bool
        let leading: Bool
    }

    public struct Frame: Equatable, Sendable {
        /// output clears the panel and draws the whole frame in one write.
        public let output: String
        /// interval is the seconds until the next tick; it matters only while `spins`.
        public let interval: Double
        public let spins: Bool
    }

    static let csi = "\u{1b}["
    /// hideCursor is written once, before the first frame.
    public static let hideCursor = csi + "?25l"

    /// body lays `spec` out in the panel `size` it took in `pane`.
    public static func body(for spec: HudSpec, size: HudPanelSize, pane: PaneMetrics) -> Body {
        let grid = HudLayout.panelGrid(size: size, pane: pane) ?? HudLayout.box(for: spec)
        return body(for: spec, grid: grid, rows: HudLayout.nativeLayout(for: spec, pane: pane).rows)
    }

    static func body(for spec: HudSpec, grid: (columns: Int, rows: Int), rows: [[HudMarkdown.Run]]) -> Body {
        Body(columns: grid.columns, rows: grid.rows, lines: rows, spinner: spec.spinner, foreground: spec.textColor,
             shared: spec.markdown || spec.alignLeading, leading: spec.alignLeading)
    }

    /// frame is the paint of `body` at `tick`.
    public static func frame(_ body: Body, tick: Int) -> Frame {
        let gutter = body.spinner == nil ? 0 : HudLayout.spinnerWidth
        let glyph = body.spinner.map { $0.frames[tick % $0.frames.count] } ?? ""
        let blockWidth = (body.lines.map(width).max() ?? 0) + gutter
        let down = csi + "E"
        let block = body.lines.enumerated().map { index, row -> String in
            let prefix = gutter > 0 && index == 0 ? glyph + String(repeating: " ", count: max(gutter - 1, 0)) : ""
            guard !row.isEmpty || !prefix.isEmpty else { return "" }
            let indent = body.shared && prefix.isEmpty ? gutter : 0
            let across = body.shared ? blockWidth : width(row) + (prefix.isEmpty ? 0 : gutter)
            let left = (body.leading ? HudLayout.horizontalPadding : (body.columns - across) / 2) + indent
            return (left > 0 ? "\(csi)\(left)C" : "") + prefix + styled(row)
        }.joined(separator: down)
        let top = max((body.rows - body.lines.count) / 2, 0)
        let output = csi + "0m" + csi + "H" + csi + "J" + foreground(body.foreground) + String(repeating: down, count: top) + block + csi + "0m"
        return Frame(output: output, interval: body.spinner?.interval ?? 0.5, spins: body.spinner != nil)
    }

    // in scalars, as agtermCore wraps the rows
    private static func width(_ row: [HudMarkdown.Run]) -> Int { row.reduce(0) { $0 + $1.text.unicodeScalars.count } }

    private static func foreground(_ hex: String?) -> String {
        guard let hex, WatermarkConfig.isValidColorHex(hex), let rgb = UInt32(hex.drop { $0 == "#" }, radix: 16) else { return "" }
        return csi + "38;2;\(rgb >> 16 & 255);\(rgb >> 8 & 255);\(rgb & 255)m"
    }

    /// styled closes every style with its own reset (22, 23, 24, 29), never SGR 0, so the panel's text color holds, and
    /// wraps a linked run in an OSC 8 hyperlink.
    private static func styled(_ row: [HudMarkdown.Run]) -> String {
        row.filter { !$0.text.isEmpty }.map { run in
            let on = codes.filter { run.style.contains($0.style) }
            let text = on.isEmpty ? run.text : csi + on.map(\.on).joined(separator: ";") + "m" + run.text
                + csi + on.map(\.off).joined(separator: ";") + "m"
            // only printable ASCII rides in the sequence, so a target cannot end it early
            guard let link = run.link, link.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return text }
            return "\u{1b}]8;;\(link)\u{1b}\\" + text + "\u{1b}]8;;\u{1b}\\"
        }.joined()
    }

    private static let codes: [(style: HudMarkdown.Style, on: String, off: String)] = [
        (.bold, "1", "22"), (.dim, "2", "22"), (.italic, "3", "23"), (.underline, "4", "24"), (.strikethrough, "9", "29"),
    ]
}
