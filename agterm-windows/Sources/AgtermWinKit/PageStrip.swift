import agtermCore

/// PageStrip is the app-drawn strip over a page overlay, which the page cannot cover, as macOS's `HtmlOverlayView` draws
/// it (umputun/agterm fa66d85d): with `--navigation` Back, Forward and Reload, then the page's identity and, dimmed, its
/// document title, then Open in Browser with Show in Explorer for a file page or Copy Link for a web page, Hide while
/// the title bar shows the overlays button, and Close. A chromeless page has no strip.
public enum PageStrip {
    public enum Button: Equatable, Hashable, Sendable {
        case back, forward, reload, browser, reveal, copyLink, hide, close
        /// collapse and expand fold a sidebar panel's page under its strip and show it again.
        case collapse, expand
        /// review is a review's text button (`ReviewStrip`); more opens the ones a narrow strip has no room for.
        case review(ReviewStripLayout.Button)
        case more

        public var label: String {
            switch self {
            case .back: L10n.t("page.button.back")
            case .forward: L10n.t("page.button.forward")
            case .reload: L10n.t("page.button.reload")
            case .browser: L10n.t("page.button.browser")
            case .reveal: L10n.t("page.button.reveal")
            case .copyLink: L10n.t("page.button.copyLink")
            case .hide: L10n.t("page.button.hide")
            case .close: L10n.t("page.button.close")
            case .collapse: L10n.t("page.button.collapse")
            case .expand: L10n.t("page.button.expand")
            case .review: ""
            case .more: L10n.t("page.button.more")
            }
        }

        /// glyph is the button's Segoe MDL2 Assets code point.
        public var glyph: UInt16 {
            switch self {
            case .back: 0xE72B       // Back
            case .forward: 0xE72A    // Forward
            case .reload: 0xE72C     // Refresh
            case .browser: 0xE774    // Globe
            case .reveal: 0xE838     // FolderOpen
            case .copyLink: 0xE71B   // Link
            case .hide: 0xE921       // ChromeMinimize
            case .close: 0xE8BB      // ChromeClose
            case .collapse: 0xE70D   // ChevronDown
            case .expand: 0xE76C     // ChevronRight
            case .review: 0
            case .more: 0xE712       // More
            }
        }
    }

    public struct Content: Equatable, Sendable {
        public let identity: String
        /// title is the document's own title, nil until it loads or when it only repeats the identity.
        public let title: String?
        /// leading sit left of the label, trailing at the right edge, each left to right.
        public let leading: [Button]
        public let trailing: [Button]
        /// disabled are the buttons shown dimmed that take no click: history the page does not have.
        public let disabled: Set<Button>
        /// faces are the text buttons' labels, tips and looks, with the width each label takes.
        public let faces: [Button: Face]
        /// alarm shows the title as a problem the user has to see.
        public let alarm: Bool
        /// titleFirst puts a page's title before its identity, which is then dimmed (upstream cc06e1871).
        public let titleFirst: Bool

        public init(identity: String, title: String?, leading: [Button] = [], trailing: [Button], disabled: Set<Button> = [],
                    faces: [Button: Face] = [:], alarm: Bool = false, titleFirst: Bool = false) {
            self.identity = identity
            self.title = title
            self.leading = leading
            self.trailing = trailing
            self.disabled = disabled
            self.faces = faces
            self.alarm = alarm
            self.titleFirst = titleFirst
        }

        /// buttons are every button in layout order, as `Layout.buttons` spans them.
        public var buttons: [Button] { leading + trailing }

        /// tip is what a button's tooltip says.
        public func tip(_ button: Button) -> String { faces[button]?.tip ?? button.label }
    }

    /// Face is a text button's label, its tooltip, its look and its label's width in pixels.
    public struct Face: Equatable, Sendable {
        public let label: String
        public let tip: String
        public let style: ReviewStrip.Style
        public let width: Int32

        public init(label: String, tip: String, style: ReviewStrip.Style, width: Int32) {
            self.label = label
            self.tip = tip
            self.style = style
            self.width = width
        }
    }

    /// content is what `page`'s strip shows, nil for a chromeless page; `hideShown` follows the title bar's overlays button.
    public static func content(_ page: HtmlOverlay, hideShown: Bool) -> Content? {
        guard !page.chromeless else { return nil }
        var identity = page.identity
        var title = page.current?.title.flatMap { $0.isEmpty || $0 == identity ? nil : $0 }
        // a titled page on this machine or its network shows its title alone
        if page.isLocalSite, let shown = title { (identity, title) = (shown, nil) }
        var trailing: [Button] = []
        if page.navigation {
            switch page.source {
            case .file: trailing = [.browser, .reveal]
            case .url: trailing = [.browser, .copyLink]
            case .replica, .image, .markdown, .text, .document, .pdf, .files, .unreadable, .review: break
            }
        }
        if hideShown { trailing.append(.hide) }
        trailing.append(.close)
        var disabled: Set<Button> = []
        if page.current?.canGoBack != true { disabled.insert(.back) }
        if page.current?.canGoForward != true { disabled.insert(.forward) }
        return Content(identity: identity, title: title, leading: page.navigation ? [.back, .forward, .reload] : [],
                       trailing: trailing, disabled: page.navigation ? disabled : [], titleFirst: true)
    }

    /// height is the strip and the rule under it in pixels at `dpi`; the rule is the strip's last pixel row.
    public static func height(dpi: UInt32) -> Int32 { scaled(Int32(HtmlOverlay.stripHeight), dpi) + 1 }

    /// Layout is the strip's parts in its own pixels: the label centred in what the buttons at either edge leave.
    public struct Layout: Equatable, Sendable {
        public struct Span: Equatable, Sendable {
            public let left, right: Int32

            public init(left: Int32, right: Int32) {
                self.left = left
                self.right = right
            }

            func contains(_ x: Int32) -> Bool { x >= left && x < right }
        }

        public let label: Span
        public let buttons: [Span]
        /// buttonTop and buttonBottom are the buttons' vertical extent, centred in the strip above the rule.
        public let buttonTop, buttonBottom: Int32

        /// `leading` buttons start at the left edge and `trailing` ones end at the right; `buttons` spans them in that order.
        /// `labels` are the label widths of trailing text buttons by index, which get a span that fits them.
        public init(width: Int32, dpi: UInt32, leading: Int = 0, trailing: Int, labels: [Int: Int32] = [:]) {
            func s(_ value: Int32) -> Int32 { scaled(value, dpi) }
            let strip = s(Int32(HtmlOverlay.stripHeight))
            buttonTop = (strip - s(20)) / 2
            buttonBottom = buttonTop + s(20)
            var left = s(10)
            var spans: [Span] = []
            for _ in 0..<leading {
                spans.append(Span(left: left, right: left + s(22)))
                left += s(22) + s(10)
            }
            var right = width - s(10)
            var ends: [Span] = []
            for index in (0..<trailing).reversed() {
                let wide = labels[index].map { $0 + 2 * s(9) } ?? s(22)
                ends.insert(Span(left: right - wide, right: right), at: 0)
                right -= wide + (labels[index] == nil ? s(10) : s(6))
            }
            buttons = spans + ends
            label = Span(left: left, right: max(right, left))
        }

        /// button is the index of the button under (`x`, `y`), nil for the rest of the strip.
        public func button(x: Int32, y: Int32) -> Int? {
            guard y >= buttonTop, y < buttonBottom else { return nil }
            return buttons.firstIndex { $0.contains(x) }
        }
    }

    /// Colors are the strip's colors (0xRRGGBB): the terminal's background lifted by the chrome's text, as macOS tints it.
    public struct Colors: Equatable, Sendable {
        public let background, text, title, separator, rule, hover, pressed, disabled: UInt32
    }

    /// colors draws on `terminal`, the background of the terminal the page covers.
    public static func colors(_ palette: ChromePalette, terminal: UInt32) -> Colors {
        let text = palette.chromeText
        let background = ChromePalette.mix(terminal, text, 0.06)
        return Colors(background: background, text: text, title: ChromePalette.mix(background, text, 0.55),
                      separator: ChromePalette.mix(background, text, 0.4), rule: ChromePalette.mix(background, text, 0.1),
                      hover: ChromePalette.mix(background, text, 0.1), pressed: ChromePalette.mix(background, text, 0.22),
                      disabled: ChromePalette.mix(background, text, 0.3))
    }

    /// face is a text button's fill and text color, as a Mac's review strip draws them: Submit in `accent`, muted while
    /// questions are still open, and the others faintly tinted.
    public static func face(_ style: ReviewStrip.Style, colors: Colors, accent: UInt32, disabled: Bool) -> (fill: UInt32, text: UInt32) {
        let text = disabled ? colors.disabled : colors.text
        switch style {
        case .main: return (ChromePalette.mix(colors.background, accent, disabled ? 0.4 : 1), contrasting(accent))
        case .held: return (ChromePalette.mix(colors.background, accent, 0.3), text)
        case .plain: return (ChromePalette.mix(colors.background, colors.text, disabled ? 0.05 : 0.09), text)
        case .on: return (ChromePalette.mix(colors.background, accent, 0.4), text)
        }
    }

    /// accent is the theme's main button color (its palette's blue), as a Mac's review strip takes it.
    public static func accent(_ theme: HtmlOverlayTheme) -> UInt32? {
        guard theme.palette.count > 4 else { return nil }
        return UInt32(theme.palette[4].drop { $0 == "#" }, radix: 16)
    }

    static func contrasting(_ color: UInt32) -> UInt32 {
        let r = Double(color >> 16 & 0xFF), g = Double(color >> 8 & 0xFF), b = Double(color & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6 ? 0x000000 : 0xFFFFFF
    }

    static func scaled(_ value: Int32, _ dpi: UInt32) -> Int32 {
        Int32((Int64(value) * Int64(dpi) + 48) / 96)
    }
}
