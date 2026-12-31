import agtermCore

/// Application menu, sidebar toggle and caption controls sharing one title row in client pixels.
public struct TitleBar: Equatable, Sendable {
    public enum Button: Int, CaseIterable, Sendable {
        case minimize, maximize, close, scratch, split, overlays, zoom, dashboard, quick, sidebar, attention, update, customCommands, recent, back, forward, settings, snoozed

        /// trailing are the action buttons before the caption buttons, left to right; the recent-sessions and Snoozed
        /// buttons and the attention indicator lead them, as macOS's first group, and one announcing an update puts its button last, as macOS's sits at the far right.
        public static let trailing: [Button] = [.scratch, .split, .overlays, .zoom, .dashboard, .quick, .customCommands, .settings]

        /// element is the Settings ▸ Interface toggle that hides the button; caption buttons, zoom and the attention indicator have none.
        public var element: InterfaceElement? {
            switch self {
            case .sidebar: .sidebarToggle
            case .scratch: .scratch
            case .split: .split
            case .overlays: .overlayToggle
            case .dashboard: .dashboard
            case .quick: .quickTerminal
            case .update: .updates
            case .customCommands: .customCommands
            case .settings: .settingsButton
            case .recent: .recentSessions
            case .snoozed: .snoozed
            case .back, .forward: .backForward
            default: nil
            }
        }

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
            case .update: .checkForUpdates
            case .customCommands: .customCommandPalette
            case .settings: .settings
            case .back: .sessionBack
            case .forward: .sessionForward
            case .snoozed: .goToSnoozed
            default: nil
            }
        }

        /// tip is the tooltip of an action button, with the keymap's chord for its command.
        public func tip(_ shortcuts: NativeMenu.Shortcuts = [:]) -> String? {
            if self == .update { return L10n.t("titleBar.updateAvailable") }
            if self == .recent { return L10n.t("titleBar.withChord", ["title": L10n.t("titleBar.recentSessions"), "chord": WindowsKeymap.label(.init(mods: [.control], key: "tab"))]) }
            if self == .snoozed {
                let chord = shortcuts[.goToSnoozed] ?? NativeMenu.Command.goToSnoozed.shortcut
                let title = L10n.t("titleBar.snoozedSessions")
                return chord.isEmpty ? title : L10n.t("titleBar.withChord", ["title": title, "chord": chord])
            }
            if self == .customCommands {
                let chord = shortcuts[.customCommandPalette] ?? NativeMenu.Command.customCommandPalette.shortcut
                let title = L10n.t("titleBar.customCommands")
                return chord.isEmpty ? title : L10n.t("titleBar.withChord", ["title": title, "chord": chord])
            }
            guard let command else { return nil }
            let chord = shortcuts[command] ?? command.shortcut
            return chord.isEmpty ? command.title : L10n.t("titleBar.withChord", ["title": command.title, "chord": chord])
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
    /// offered are the bar's action buttons: `Button.trailing` less the hidden ones, after the attention indicator when it is shown.
    private let offered: [Button]
    private let sidebarToggle: Bool
    private let backForward: Bool
    private let windowMark: WindowMark?
    /// dashboard is the open dashboard's stripped bar: its title and the dashboard button, which exits it, beside the
    /// caption buttons, as upstream's dashboardTitlebar.
    public let dashboard: Bool
    /// mode is Settings ▸ Appearance ▸ Toolbar. Normal is taller, for the title's second line; Hidden keeps only a strip
    /// to resize the window from its top edge, or to drag a maximized one, and draws and hits nothing else.
    public let mode: ToolbarMode

    /// A `hidden` bar, the full-screen window's, has no height, so nothing in it is drawn or hit. `elements` are the
    /// Settings ▸ Interface elements hidden; the buttons left close up. `update` is an update waiting on the user, the
    /// one button shown by state. The default leaves out the Custom Commands, Back/Forward and Snoozed buttons, off until Settings shows
    /// them, as on macOS.
    public init(width: Int32, sidebarWidth: Int32, dpi: UInt32, hidden: Bool = false, mode: ToolbarMode = .compact, attention: Bool = false,
                elements: Set<InterfaceElement> = [.customCommands, .backForward, .snoozed], update: Bool = false, windowMark: WindowMark? = nil,
                dashboard: Bool = false) {
        func scaled(_ value: Int32) -> Int32 { Int32((Int64(value) * Int64(dpi) + 48) / 96) }
        self.width = width
        self.sidebarWidth = sidebarWidth
        self.dpi = dpi
        self.mode = mode
        let bare = mode == .hidden
        self.windowMark = dashboard || bare ? nil : windowMark
        self.dashboard = dashboard
        height = hidden ? 0 : scaled(mode == .hidden ? 4 : mode == .normal ? 52 : 40)
        contentTop = height
        actionWidth = scaled(40)
        captionWidth = scaled(46)
        offered = bare ? [] : dashboard ? [.dashboard] : (elements.contains(.recentSessions) ? [] : [.recent])
            + (elements.contains(.snoozed) ? [] : [.snoozed]) + (attention ? [.attention] : []) + Button.trailing.filter { $0.element.map { !elements.contains($0) } ?? true }
            + (update && !elements.contains(.updates) ? [.update] : [])
        sidebarToggle = !dashboard && !bare && !elements.contains(.sidebarToggle)
        backForward = !dashboard && !bare && !elements.contains(.backForward)
    }

    /// appIcon is the strip on the bar's left edge for the application icon and system menu.
    public var appIcon: Span { Span(left: 0, right: mode == .hidden ? 0 : actionWidth) }

    /// trailing are the `offered` buttons that fit right of the sidebar toggle and Back/Forward pushed to the window mark;
    /// a narrow window drops them from the left, as the menus fold, rather than draw two on top of each other.
    public var trailing: [Button] {
        let floor = chromeAnchor(windowMark) + (showsToggle ? actionWidth : 0) + (showsBackForward ? 2 * actionWidth : 0) + actionWidth / 4
        var shown = offered[...]
        while !shown.isEmpty, Self.left(of: shown, width: width, captionWidth: captionWidth, actionWidth: actionWidth) < floor {
            shown = shown.dropFirst()
        }
        return Array(shown)
    }

    /// showsToggle and showsBackForward drop the leading buttons too once the window is too narrow for them beside the
    /// caption buttons, the toggle last.
    private var showsToggle: Bool { sidebarToggle && leadingRoom >= actionWidth }
    private var showsBackForward: Bool { backForward && leadingRoom >= (showsToggle ? actionWidth : 0) + 2 * actionWidth }
    private var leadingRoom: Int32 { width - 3 * captionWidth - chromeAnchor(windowMark) }

    private static let windowWide: Set<Button> = [.dashboard, .quick, .customCommands, .settings, .update]

    private static func left(of buttons: ArraySlice<Button>, width: Int32, captionWidth: Int32, actionWidth: Int32) -> Int32 {
        let groupGap = buttons.first.map { !windowWide.contains($0) } == true && buttons.contains(where: windowWide.contains) ? actionWidth / 4 : 0
        return width - 3 * captionWidth - Int32(buttons.count) * actionWidth - groupGap
    }

    /// shows is whether the bar draws `button`.
    public func shows(_ button: Button) -> Bool {
        guard mode != .hidden else { return false }
        return button.isCaption || trailing.contains(button) || (button == .sidebar && showsToggle) || ((button == .back || button == .forward) && showsBackForward)
    }

    public func span(of button: Button) -> Span {
        let trailing = trailing
        if let index = trailing.firstIndex(of: button) {
            // the window-wide dashboard and quick terminal stand apart from the session's buttons
            let groupGap = !Self.windowWide.contains(button) && trailing.contains(where: Self.windowWide.contains) ? actionWidth / 4 : 0
            let right = width - 3 * captionWidth - Int32(trailing.count - 1 - index) * actionWidth - groupGap
            return Span(left: right - actionWidth, right: right)
        }
        switch button {
        case .sidebar:
            // agwinterm's layout: the toggle ends the sidebar column; with the sidebar hidden it sits after the window mark.
            // In a window too narrow for that it slides left so as not to touch the action buttons.
            let anchor = chromeAnchor(windowMark)
            let room = actionsLeft - actionWidth / 4 - actionWidth - (showsBackForward ? 2 * actionWidth : 0)
            let left = sidebarWidth > 0 ? max(anchor, min(sidebarWidth - actionWidth, room)) : anchor
            return Span(left: left, right: left + (showsToggle ? actionWidth : 0))
        case .back, .forward:
            // macOS's pair right after the sidebar toggle, before the menu, over the terminal when the sidebar shows
            let width = showsBackForward ? actionWidth : 0
            let start = max(span(of: .sidebar).right, min(sidebarWidth, actionsLeft - actionWidth / 4 - 2 * width))
            let left = start + (button == .forward ? width : 0)
            return Span(left: left, right: left + width)
        case .minimize: return Span(left: width - 3 * captionWidth, right: width - 2 * captionWidth)
        case .maximize: return Span(left: width - 2 * captionWidth, right: width - captionWidth)
        case .attention, .update, .recent: return Span(left: 0, right: 0)
        default: return Span(left: width - captionWidth, right: width)
        }
    }

    /// The session name follows the menu, which starts over the terminal.
    public var title: Span {
        guard mode != .hidden else { return Span(left: 0, right: 0) }
        let gap = actionWidth / 4
        let menuEnd = menuSpans.last?.span.right ?? leadingEnd
        return Span(left: menuEnd + gap, right: actionsLeft - gap)
    }

    public var menuSpans: [(index: Int, span: Span)] {
        if dashboard || mode == .hidden { return [] }
        return MenuBarLayout.menuSpans(origin: leadingEnd + actionWidth / 4,
                                limit: actionsLeft - actionWidth / 4, dpi: dpi)
    }

    /// leadingEnd is where the buttons left of the menu end: the sidebar toggle's, then Back and Forward.
    private var leadingEnd: Int32 { max(sidebarWidth, span(of: .sidebar).right, span(of: .forward).right) }

    /// actionsLeft is where the action buttons start, the caption buttons' edge when every one is hidden.
    private var actionsLeft: Int32 { trailing.first.map { span(of: $0).left } ?? width - 3 * captionWidth }

    public func menuTab(x: Int32, y: Int32) -> Int? {
        guard y >= 0, y < height else { return nil }
        return menuSpans.first { x >= $0.span.left && x < $0.span.right }?.index
    }

    public func hit(x: Int32, y: Int32, topBorder: Int32) -> Hit {
        guard y >= 0, x >= 0, x < width else { return .outside }
        guard y < height else { return .outside }
        if y < topBorder { return .top }
        if mode == .hidden { return .caption }
        let caption: [Button] = [.close, .maximize, .minimize]
        if let button = caption.first(where: { x >= span(of: $0).left && x < span(of: $0).right }) { return .button(button) }
        if x < appIcon.right { return .appIcon }
        let sidebar = span(of: .sidebar)
        if x >= sidebar.left, x < sidebar.right { return .button(.sidebar) }
        if let step = [Button.back, .forward].first(where: { x >= span(of: $0).left && x < span(of: $0).right }) { return .button(step) }
        if let index = menuTab(x: x, y: y) { return .menuTab(index) }
        if let button = trailing.first(where: { x >= span(of: $0).left && x < span(of: $0).right }) { return .button(button) }
        return .caption
    }
}

extension TitleBar {
    /// caption is the bar's text as a Mac's title bar composes it: the workspace's and the session's names, the host serving
    /// an attached session after a cloud, then the context an agent set, less what `hidden` takes out of the bar; the
    /// window's own text, the taskbar's, passes neither workspace nor host and keeps the rest. In `normal` mode the context,
    /// else `detail`, the focused pane's title or folder, takes a second line after a line feed.
    public static func caption(name: String?, context: String?, workspace: String? = nil, host: String? = nil, detail: String? = nil,
                               hidden: Set<InterfaceElement> = [], mode: ToolbarMode = .compact) -> String {
        guard let name else { return "agterm" }
        let parts = TitlebarComposition.Parts(workspaceName: hidden.contains(.workspaceName) ? nil : workspace,
                                              sessionName: hidden.contains(.sessionName) ? nil : name,
                                              context: context.flatMap { $0.isEmpty || hidden.contains(.sessionContext) ? nil : $0 },
                                              remoteHost: hidden.contains(.remoteHost) ? nil : host.map(TerminalText.sanitized))
        let line = TitlebarComposition.compose(parts, mode: .normal)
        if mode == .normal {
            let first = [line.title.isEmpty ? nil : line.title, line.host.map { "\u{2601} \($0)" }].compactMap { $0 }.joined(separator: " \u{2014} ")
            let second = (parts.context ?? detail.map(TerminalText.sanitized) ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            return second.isEmpty ? first : first + "\n" + second
        }
        return [line.title.isEmpty ? nil : line.title, line.host.map { "\u{2601} \($0)" }, parts.context]
            .compactMap { $0 }.joined(separator: " \u{2014} ")
    }
}
