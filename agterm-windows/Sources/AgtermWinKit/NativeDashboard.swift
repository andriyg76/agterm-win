import Foundation
import agtermCore

/// NativeDashboard lays out the dashboard as upstream's DashboardView draws it: up to nine panes' terminals in a view-only
/// grid of rounded cards over the window body, each named by a chip on its bottom-right frame line that carries the
/// session's agent status.
public enum NativeDashboard {
    public typealias Rect = NativeOverlay.Rect

    /// Metrics are upstream's DashboardView constants in pixels at `dpi`.
    public struct Metrics: Equatable, Sendable {
        /// gap is between cards and around them, wider than `chipDrop` so a chip clears the card below
        public let gap: Int32
        public let radius: Float
        public let ring: Float
        /// inset keeps a terminal's corners inside the rounded frame
        public let inset: Int32
        public let chipHeight: Int32
        public let chipPadding: Int32
        public let chipMargin: Int32
        /// chipDrop is how far a chip hangs below its card, so it straddles the frame line
        public let chipDrop: Int32

        public init(dpi: UInt32) {
            func scaled(_ value: Int32) -> Int32 { Int32((Int64(value) * Int64(dpi) + 48) / 96) }
            let scale = Float(dpi) / 96
            gap = scaled(12)
            radius = 6 * scale
            ring = 1.5 * scale
            inset = scaled(3)
            chipHeight = scaled(18)
            chipPadding = scaled(6)
            chipMargin = scaled(6)
            chipDrop = scaled(8)
        }
    }

    public struct Cell: Equatable, Sendable {
        /// frame is the card, terminal the part of it the pane's terminal shows in: inside the rounded corners and above
        /// the chip, whose upper half the terminal's own window would hide.
        public let frame: Rect
        public let terminal: Rect
    }

    /// mruSessions are the MRU grid's sessions, most recent first: the terminal sessions in `store`'s navigation scope
    /// (the flagged view, the workspace filter), as upstream's `recentSessions(limit:)` draws them (umputun/agterm#1238),
    /// so Enter on a cell never selects a session the filter hides. `recent` is the window's selection history; with
    /// `fill`, the scope's other sessions follow it in sidebar order, as the GUI toggle fills its grid.
    @MainActor
    public static func mruSessions(recent: [UUID], store: AppStore, fill: Bool = false) -> [UUID] {
        mruSessions(recent: recent, stores: [store], fill: fill)
    }

    /// mruSessions(recent:stores:fill:) is the same over several trees, as a server window grids its catalogs' sessions;
    /// the fill follows the trees in order.
    @MainActor
    public static func mruSessions(recent: [UUID], stores: [AppStore], fill: Bool = false) -> [UUID] {
        let scope = stores.flatMap { $0.navigableSessions.filter { $0.content == .terminal }.map(\.id) }
        let inScope = Set(scope)
        let ordered = recent.filter(inScope.contains)
        return fill ? ordered + scope.filter { !ordered.contains($0) } : ordered
    }

    /// cells splits `area` into the grid for `count` members, row by row, `metrics.gap` apart and from the edges; a
    /// short last row keeps the full rows' card size.
    public static func cells(in area: Rect, count: Int, metrics: Metrics) -> [Cell] {
        guard count > 0 else { return [] }
        let gap = metrics.gap
        let (columns, rows) = DashboardLayout.grid(count: count)
        let width = max((area.width - gap * Int32(columns + 1)) / Int32(columns), 1)
        let height = max((area.height - gap * Int32(rows + 1)) / Int32(rows), 1)
        let bottom = max(metrics.inset, metrics.chipHeight - metrics.chipDrop + 1)
        return (0..<min(count, DashboardLayout.maxCells)).map { index in
            let (column, row) = DashboardLayout.cell(index: index, cols: columns)
            let frame = Rect(x: area.x + gap + Int32(column) * (width + gap), y: area.y + gap + Int32(row) * (height + gap),
                             width: width, height: height)
            let terminal = Rect(x: frame.x + metrics.inset, y: frame.y + metrics.inset, width: max(width - 2 * metrics.inset, 1),
                                height: max(height - metrics.inset - bottom, 1))
            return Cell(frame: frame, terminal: terminal)
        }
    }

    /// cell is the index of the cell holding a point, nil between cells.
    public static func cell(at x: Int32, _ y: Int32, in cells: [Cell]) -> Int? {
        cells.firstIndex { x >= $0.frame.x && x < $0.frame.x + $0.frame.width && y >= $0.frame.y && y < $0.frame.y + $0.frame.height }
    }

    /// Target is a resolved `dashboard` argument: a session, and the pane its `:left`/`:right` names, nil for both.
    public struct Target: Equatable, Sendable {
        public let session: UUID
        public let pane: TerminalZoomSurface?

        public init(session: UUID, pane: TerminalZoomSurface?) {
            self.session = session
            self.pane = pane
        }
    }

    /// members expands targets into cells as AppStore.dashboardPaneCells does: a bare session is its primary pane and,
    /// with a split, its split pane; a repeat is dropped, and so is everything past `limit`, which `dropped` counts.
    public static func members(for targets: [Target], hasSplit: (UUID) -> Bool,
                               limit: Int = DashboardLayout.maxCells) -> (members: [DashboardMember], dropped: Int) {
        var expanded: [DashboardMember] = []
        var seen = Set<DashboardMember>()
        for target in targets {
            var cells = [DashboardMember(session: target.session, surface: target.pane ?? .primary)]
            if target.pane == nil, hasSplit(target.session) { cells.append(DashboardMember(session: target.session, surface: .split)) }
            for cell in cells where seen.insert(cell).inserted { expanded.append(cell) }
        }
        let capped = Array(expanded.prefix(limit))
        return (capped, expanded.count - capped.count)
    }

    /// fontModeName is `tree`'s `dashboardFontMode`.
    public static func fontModeName(_ mode: DashboardFontMode) -> String {
        switch mode {
        case .untouched: "untouched"
        case .fixed: "fixed"
        case .auto: "auto"
        }
    }

    /// label is a chip's text: the session's name and, for a split session, an arrow at the pane the cell shows.
    public static func label(name: String, member: DashboardMember, split: SplitAxis?) -> String {
        guard let split else { return name }
        let primary = member.surface == .primary
        return name + (split == .topBottom ? (primary ? " \u{25B2}" : " \u{25BC}") : (primary ? " \u{25C0}" : " \u{25B6}"))
    }

    /// middleTruncated is `text` cut in the middle with an ellipsis to fit `limit` as `width` measures it, so a name's
    /// end and a pane's arrow stay.
    public static func middleTruncated(_ text: String, limit: Int32, width: (String) -> Int32) -> String {
        guard width(text) > limit else { return text }
        let characters = Array(text)
        func cut(_ kept: Int) -> String {
            String(characters.prefix((kept + 1) / 2)) + "\u{2026}" + String(characters.suffix(kept / 2))
        }
        var low = 0, high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if width(cut(middle)) <= limit { low = middle } else { high = middle - 1 }
        }
        return cut(low)
    }

    /// chip is the name chip's rectangle for `textWidth` of label: right-aligned on the card's bottom frame line, no wider
    /// than the card leaves.
    public static func chip(of cell: Cell, textWidth: Int32, metrics: Metrics) -> Rect {
        let frame = cell.frame
        let width = max(min(textWidth + 2 * metrics.chipPadding, frame.width - 2 * metrics.chipMargin), 0)
        let bottom = frame.y + frame.height + metrics.chipDrop
        return Rect(x: frame.x + frame.width - metrics.chipMargin - width, y: bottom - metrics.chipHeight, width: width,
                    height: metrics.chipHeight)
    }

    /// labelLimit is the widest label a card's chip holds.
    public static func labelLimit(of cell: Cell, metrics: Metrics) -> Int32 {
        max(cell.frame.width - 2 * (metrics.chipMargin + metrics.chipPadding), 0)
    }

    /// Chip is a chip's colors, 0xRRGGBB. `wash` is the color a blinking status pulses toward, nil for one that holds still.
    public struct Chip: Equatable, Sendable {
        public let fill: UInt32
        public let text: UInt32
        public let wash: UInt32?

        public init(fill: UInt32, text: UInt32, wash: UInt32?) {
            self.fill = fill
            self.text = text
            self.wash = wash
        }

        /// fill(wash:) is the fill under a wash at `level`, 0 to 1: the capsule stays opaque, never fading to the card.
        public func fill(wash level: Double) -> UInt32 {
            guard let wash, level > 0 else { return fill }
            return ChromePalette.mix(fill, wash, Float(min(level, 1)))
        }
    }

    /// unselectedTextShare is an idle chip's text on a card that is not highlighted, mixed into its fill.
    public static let unselectedTextShare: Float = 0.55

    /// chip colors a chip as upstream's DashboardCaptionPill: a status fills it with `statusRGB`, the color the sidebar's
    /// glyph takes, under black or white text by luminance, and a blinking one washes toward the color away from the
    /// text; idle takes the theme's selection colors, its text muted off the highlighted card.
    public static func chip(indicator: AgentIndicator, statusRGB: UInt32?, highlighted: Bool, idleFill: UInt32, idleText: UInt32) -> Chip {
        guard indicator.status != .idle, let fill = statusRGB else {
            let text = highlighted ? idleText : ChromePalette.mix(idleFill, idleText, unselectedTextShare)
            return Chip(fill: idleFill, text: text, wash: nil)
        }
        let text: UInt32 = relativeLuminance(fill) > 0.179 ? 0x000000 : 0xFFFFFF
        return Chip(fill: fill, text: text, wash: indicator.blink ? 0xFFFFFF - text : nil)
    }

    /// idleColors are an idle chip's fill and text: the theme's selection colors, else a wash of the chrome text over the
    /// terminal background and the chrome text.
    public static func idleColors(theme: TerminalTheme?, background: UInt32, chromeText: UInt32) -> (fill: UInt32, text: UInt32) {
        (theme?.selectionBackground ?? ChromePalette.mix(background, chromeText, 0.22), theme?.selectionForeground ?? chromeText)
    }

    /// border is an unhighlighted card's frame: the chrome text at 12% over the terminal background.
    public static func border(background: UInt32, chromeText: UInt32) -> UInt32 { ChromePalette.mix(background, chromeText, 0.12) }

    /// washPeak and pulseHalf are upstream's wash: 0.75 at its deepest, 0.45 s each way, eased in and out.
    public static let washPeak = 0.75
    public static let pulseHalf: UInt64 = 450

    /// washLevel is a blinking chip's wash at `milliseconds`, from the clock so a late frame skips ahead.
    public static func washLevel(milliseconds: UInt64) -> Double {
        let phase = Double(milliseconds % (2 * pulseHalf)) / Double(pulseHalf)
        let ramp = phase <= 1 ? phase : 2 - phase
        return washPeak * (1 - cos(Double.pi * ramp)) / 2
    }

    /// clickDelay is how long a clicked card shows its ring before the click enters it, upstream's 0.18 s.
    public static let clickDelay: UInt32 = 180

    /// title is the stripped title bar's text: "Dashboard", and the window's own name when it has one.
    public static func title(windowName: String?) -> String {
        windowName.map { "\(L10n.t("shell.dashboard")) \u{2014} \($0)" } ?? L10n.t("shell.dashboard")
    }

    private static func relativeLuminance(_ rgb: UInt32) -> Double {
        func linear(_ channel: UInt32) -> Double {
            let value = Double(channel & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb)
    }
}

/// QuickPanel places the quick terminal: QuickTerminalMetrics' size on the monitor under the pointer, centred across
/// it and a little below its top.
public enum QuickPanel {
    public static func frame(work: NativeOverlay.Rect, dpi: UInt32, sizePercent: Int? = nil) -> NativeOverlay.Rect {
        let scale = Double(max(dpi, 1)) / 96
        let visible = WindowGeometry.Size(width: Double(work.width) / scale, height: Double(work.height) / scale)
        let size = QuickTerminalMetrics.panelSize(visible: visible, sizePercent: sizePercent)
        let width = min(Int32((size.width * scale).rounded()), work.width), height = min(Int32((size.height * scale).rounded()), work.height)
        let top = work.y + min((work.height - height) / 2, Int32((48 * scale).rounded()))
        return NativeOverlay.Rect(x: work.x + (work.width - width) / 2, y: top, width: width, height: height)
    }
}
