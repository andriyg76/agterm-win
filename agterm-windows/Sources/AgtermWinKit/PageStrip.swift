import agtermCore

/// PageStrip is the app-drawn strip over a page overlay, which the page cannot cover, as macOS's `HtmlOverlayView` draws
/// it: the page's identity and, dimmed, its document title, then Hide while the title bar shows the overlays button, and
/// Close. A chromeless page has no strip. macOS's `--navigation` buttons wait for the page view's history.
public enum PageStrip {
    public enum Button: Equatable, Sendable {
        case hide, close

        public var label: String {
            switch self {
            case .hide: "Hide"
            case .close: "Close"
            }
        }

        /// glyph is the button's Segoe MDL2 Assets code point.
        public var glyph: UInt16 {
            switch self {
            case .hide: 0xE921   // ChromeMinimize
            case .close: 0xE8BB  // ChromeClose
            }
        }
    }

    public struct Content: Equatable, Sendable {
        public let identity: String
        /// title is the document's own title, nil until it loads or when it only repeats the identity.
        public let title: String?
        public let buttons: [Button]

        public init(identity: String, title: String?, buttons: [Button]) {
            self.identity = identity
            self.title = title
            self.buttons = buttons
        }
    }

    /// content is what `page`'s strip shows, nil for a chromeless page; `hideShown` follows the title bar's overlays button.
    public static func content(_ page: HtmlOverlay, hideShown: Bool) -> Content? {
        guard !page.chromeless else { return nil }
        // the Windows page view reports its title as the current page, so the identity comes from the source alone
        var source = page
        source.current = nil
        let identity = source.identity
        let title = page.current?.title.flatMap { $0.isEmpty || $0 == identity ? nil : $0 }
        return Content(identity: identity, title: title, buttons: hideShown ? [.hide, .close] : [.close])
    }

    /// height is the strip and the rule under it in pixels at `dpi`; the rule is the strip's last pixel row.
    public static func height(dpi: UInt32) -> Int32 { scaled(Int32(HtmlOverlay.stripHeight), dpi) + 1 }

    /// Layout is the strip's parts in its own pixels: the label centred in what the buttons at the right edge leave.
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

        public init(width: Int32, dpi: UInt32, buttonCount: Int) {
            func s(_ value: Int32) -> Int32 { scaled(value, dpi) }
            let strip = s(Int32(HtmlOverlay.stripHeight))
            buttonTop = (strip - s(20)) / 2
            buttonBottom = buttonTop + s(20)
            var right = width - s(10)
            var spans: [Span] = []
            for _ in 0..<buttonCount {
                spans.insert(Span(left: right - s(22), right: right), at: 0)
                right -= s(22) + s(10)
            }
            buttons = spans
            label = Span(left: s(10), right: max(right, s(10)))
        }

        /// button is the index of the button under (`x`, `y`), nil for the rest of the strip.
        public func button(x: Int32, y: Int32) -> Int? {
            guard y >= buttonTop, y < buttonBottom else { return nil }
            return buttons.firstIndex { $0.contains(x) }
        }
    }

    /// Colors are the strip's colors (0xRRGGBB): the terminal's background lifted by the chrome's text, as macOS tints it.
    public struct Colors: Equatable, Sendable {
        public let background, text, title, separator, rule, hover, pressed: UInt32
    }

    /// colors draws on `terminal`, the background of the terminal the page covers.
    public static func colors(_ palette: ChromePalette, terminal: UInt32) -> Colors {
        let text = palette.chromeText
        let background = ChromePalette.mix(terminal, text, 0.06)
        return Colors(background: background, text: text, title: ChromePalette.mix(background, text, 0.55),
                      separator: ChromePalette.mix(background, text, 0.4), rule: ChromePalette.mix(background, text, 0.1),
                      hover: ChromePalette.mix(background, text, 0.1), pressed: ChromePalette.mix(background, text, 0.22))
    }

    static func scaled(_ value: Int32, _ dpi: UInt32) -> Int32 {
        Int32((Int64(value) * Int64(dpi) + 48) / 96)
    }
}
