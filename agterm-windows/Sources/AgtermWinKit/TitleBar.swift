/// Application menu, sidebar toggle and caption controls sharing one title row in client pixels.
public struct TitleBar: Equatable, Sendable {
    public enum Button: Int, CaseIterable, Sendable {
        case minimize, maximize, close, scratch, split, overlays, zoom, dashboard, quick, sidebar, attention

        /// trailing are the action buttons before the caption buttons, left to right; a bar showing the attention
        /// indicator puts it first.
        public static let trailing: [Button] = [.scratch, .split, .overlays, .zoom, .dashboard, .quick]

        /// isCaption is whether Windows handles the button as the frame's own (HTMINBUTTON and the rest), which is
        /// what gives maximize its Snap Layouts flyout.
        public var isCaption: Bool { self == .minimize || self == .maximize || self == .close }

        /// command is what an action button runs.
        public var command: NativeMenu.Command? {
            switch self {
            case .sidebar: .toggleSidebar
            case .scratch: .toggleScratch
            case .overlays: .toggleOverlay
            case .quick: .quickTerminal
            case .split: .toggleSplit
            case .dashboard: .dashboard
            case .zoom: .toggleTerminalZoom
            case .attention: .attentionPalette
            default: nil
            }
        }

        /// tip is the tooltip of an action button, with the keymap's chord for its command.
        public func tip(_ shortcuts: NativeMenu.Shortcuts = [:]) -> String? {
            guard let command else { return nil }
            let chord = shortcuts[command] ?? command.shortcut
            return chord.isEmpty ? command.title : "\(command.title) (\(chord))"
        }
    }

    public enum Hit: Equatable, Sendable {
        case button(Button)
        /// appIcon is the window icon on the bar's left; a click opens the system menu.
        case appIcon
        /// menuTab is a title-bar menu label; clicks stay on the client so the shell opens the popup.
        case menuTab(Int)
        /// caption drags the window and double-clicks maximize it.
        case caption
        /// top resizes the window from its top edge.
        case top
        case outside
    }

    public struct Span: Equatable, Sendable {
        public let left: Int32
        public let right: Int32

        public init(left: Int32, right: Int32) {
            self.left = left
            self.right = right
        }

        public var isEmpty: Bool { right <= left }
    }

    public let width: Int32
    public let height: Int32
    public let contentTop: Int32
    public let actionWidth: Int32
    public let captionWidth: Int32
    private let sidebarWidth: Int32
    public let dpi: UInt32
    /// trailing are the bar's action buttons: `Button.trailing`, after the attention indicator when it is shown.
    public let trailing: [Button]

    /// A `hidden` bar, the full-screen window's, has no height, so nothing in it is drawn or hit.
    public init(width: Int32, sidebarWidth: Int32, dpi: UInt32, hidden: Bool = false, attention: Bool = false) {
        func scaled(_ value: Int32) -> Int32 { Int32((Int64(value) * Int64(dpi) + 48) / 96) }
        self.width = width
        self.sidebarWidth = sidebarWidth
        self.dpi = dpi
        height = hidden ? 0 : scaled(40)
        contentTop = height
        actionWidth = scaled(40)
        captionWidth = scaled(46)
        trailing = (attention ? [.attention] : []) + Button.trailing
    }

    /// appIcon is the strip on the bar's left edge for the application icon and system menu.
    public var appIcon: Span { Span(left: 0, right: actionWidth) }

    public func span(of button: Button) -> Span {
        if let index = trailing.firstIndex(of: button) {
            let groupGap = index < trailing.count - 2 ? actionWidth / 4 : 0
            let right = width - 3 * captionWidth - Int32(trailing.count - 1 - index) * actionWidth - groupGap
            return Span(left: right - actionWidth, right: right)
        }
        switch button {
        case .sidebar: return Span(left: appIcon.right, right: appIcon.right + actionWidth)
        case .minimize: return Span(left: width - 3 * captionWidth, right: width - 2 * captionWidth)
        case .maximize: return Span(left: width - 2 * captionWidth, right: width - captionWidth)
        case .attention: return Span(left: 0, right: 0)
        default: return Span(left: width - captionWidth, right: width)
        }
    }

    /// Keep the session name clear of the menu and aligned with the terminal when space permits.
    public var title: Span {
        let gap = actionWidth / 4
        let menuEnd = menuSpans.last?.span.right ?? span(of: .sidebar).right
        return Span(left: max(sidebarWidth, menuEnd) + gap, right: span(of: trailing[0]).left - gap)
    }

    public var menuSpans: [(index: Int, span: Span)] {
        MenuBarLayout.menuSpans(origin: span(of: .sidebar).right + actionWidth / 4,
                                limit: span(of: trailing[0]).left - actionWidth / 4, dpi: dpi)
    }

    public func menuTab(x: Int32, y: Int32) -> Int? {
        guard y >= 0, y < height else { return nil }
        return menuSpans.first { x >= $0.span.left && x < $0.span.right }?.index
    }

    public func hit(x: Int32, y: Int32, topBorder: Int32) -> Hit {
        guard y >= 0, x >= 0, x < width else { return .outside }
        guard y < height else { return .outside }
        if y < topBorder { return .top }
        let caption: [Button] = [.close, .maximize, .minimize]
        if let button = caption.first(where: { x >= span(of: $0).left && x < span(of: $0).right }) { return .button(button) }
        if x < appIcon.right { return .appIcon }
        let sidebar = span(of: .sidebar)
        if x >= sidebar.left, x < sidebar.right { return .button(.sidebar) }
        if let index = menuTab(x: x, y: y) { return .menuTab(index) }
        if let button = trailing.first(where: { x >= span(of: $0).left && x < span(of: $0).right }) { return .button(button) }
        return .caption
    }
}

extension TitleBar {
    /// AttentionTone is how the attention indicator reads, as on a Mac: dimmed with no session needing you, plain while
    /// one is active or completed, amber while any is blocked.
    public enum AttentionTone: Equatable, Sendable {
        case dimmed, plain, blocked

        public init(_ statuses: [AgentStatus]) {
            self = statuses.contains(.blocked) ? .blocked : statuses.contains { $0 != .idle } ? .plain : .dimmed
        }
    }

    /// caption is the bar's text: the session's name, then the context an agent set for it, as a Mac's title bar shows it.
    public static func caption(name: String?, context: String?) -> String {
        guard let name else { return "agterm" }
        guard let context, !context.isEmpty else { return name }
        return "\(name) \u{2014} \(context)"
    }
}
