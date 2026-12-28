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

        public var label: String {
            switch self {
            case .back: "Back"
            case .forward: "Forward"
            case .reload: "Reload"
            case .browser: "Open in Browser"
            case .reveal: "Show in Explorer"
            case .copyLink: "Copy Link"
            case .hide: "Hide"
            case .close: "Close"
            case .collapse: "Collapse"
            case .expand: "Expand"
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

        public init(identity: String, title: String?, leading: [Button] = [], trailing: [Button], disabled: Set<Button> = []) {
            self.identity = identity
            self.title = title
            self.leading = leading
            self.trailing = trailing
            self.disabled = disabled
        }

        /// buttons are every button in layout order, as `Layout.buttons` spans them.
        public var buttons: [Button] { leading + trailing }
    }

    /// content is what `page`'s strip shows, nil for a chromeless page; `hideShown` follows the title bar's overlays button.
    public static func content(_ page: HtmlOverlay, hideShown: Bool) -> Content? {
        guard !page.chromeless else { return nil }
        let identity = page.identity
        let title = page.current?.title.flatMap { $0.isEmpty || $0 == identity ? nil : $0 }
        var trailing: [Button] = []
        if page.navigation {
            switch page.source {
            case .file: trailing = [.browser, .reveal]
            case .url: trailing = [.browser, .copyLink]
            case .replica, .image, .markdown, .text, .document, .pdf, .unreadable, .review: break
            }
        }
        if hideShown { trailing.append(.hide) }
        trailing.append(.close)
        var disabled: Set<Button> = []
        if page.current?.canGoBack != true { disabled.insert(.back) }
        if page.current?.canGoForward != true { disabled.insert(.forward) }
        return Content(identity: identity, title: title, leading: page.navigation ? [.back, .forward, .reload] : [],
                       trailing: trailing, disabled: page.navigation ? disabled : [])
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
        public init(width: Int32, dpi: UInt32, leading: Int = 0, trailing: Int) {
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
            for _ in 0..<trailing {
                ends.insert(Span(left: right - s(22), right: right), at: 0)
                right -= s(22) + s(10)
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

    static func scaled(_ value: Int32, _ dpi: UInt32) -> Int32 {
        Int32((Int64(value) * Int64(dpi) + 48) / 96)
    }
}
