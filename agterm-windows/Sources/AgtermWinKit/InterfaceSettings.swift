import agtermCore

/// InterfaceSettings are Settings ▸ Interface: macOS's chrome toggles for the elements agterm-win draws, the sidebar's info
/// line and the quick terminal's size, stored and resolved as macOS's `AppSettings` fields of the same names.
public struct InterfaceSettings: Codable, Equatable, Sendable {
    public var hiddenInterfaceElements: [String]?
    public var shownInterfaceElements: [String]?
    public var sessionInfoDisplay: String?
    public var quickTerminalSizePercent: Int?
    /// sidebarDensity is macOS's Settings ▸ Appearance ▸ Sidebar density, raw as macOS stores it; nil is Default.
    public var sidebarDensity: String?
    /// dialogStyle is a `DialogStyle` raw value; nil is classic. Fork delta (#311).
    public var dialogStyle: String?
    /// appIcon is an `AppIconColor` raw value; nil is the installer's choice, else indigo. Fork delta.
    public var appIcon: String?
    /// autoHideSidebarInactiveWindows is macOS's Settings ▸ Interface ▸ Sidebar ▸ Active window only: with several
    /// windows open, only the frontmost shows its sidebar (agtermCore `InactiveWindowSidebar`); nil is off.
    public var autoHideSidebarInactiveWindows: Bool?
    /// toolbarMode is macOS's Settings ▸ Appearance ▸ Toolbar, a `ToolbarMode` raw value; nil is Compact.
    public var toolbarMode: String?

    /// activeWindowOnly reads `autoHideSidebarInactiveWindows`, and stores off as nil, as macOS does.
    public var activeWindowOnly: Bool {
        get { autoHideSidebarInactiveWindows ?? false }
        set { autoHideSidebarInactiveWindows = newValue ? true : nil }
    }

    public init() {}

    /// icon is the app icon's color, falling back to `installed`, the installer's, then indigo.
    public func icon(installed: AppIconColor?) -> AppIconColor {
        appIcon.flatMap(AppIconColor.init(rawValue:)) ?? installed ?? .indigo
    }

    /// setIcon records `color`, as nil when it is what the fallback already gives.
    public mutating func setIcon(_ color: AppIconColor, installed: AppIconColor?) {
        appIcon = color == (installed ?? .indigo) ? nil : color.rawValue
    }

    /// drawn are the elements agterm-win's title bar, sidebar footer and sidebar rows have; the rest of macOS's catalog has no control here.
    static let drawn: Set<InterfaceElement> = [.sidebarToggle, .backForward, .workspaceName, .sessionName, .windowName, .remoteHost, .sessionContext, .recentSessions, .snoozed, .scratch, .split, .overlayToggle,
                                               .dashboard, .quickTerminal, .customCommands, .settingsButton, .updates, .newWorkspace, .newSession, .flaggedView, .focusFilter, .workspaceAddSession, .workspaceIcons,
                                               .sessionIcons, .workspaceChevrons, .sessionProgress]

    /// elements are the section's toggles, in the order macOS's tab lists them.
    public static func elements(in section: InterfaceElement.Section) -> [InterfaceElement] {
        InterfaceElement.settingsOrder(in: section, windows: true).filter(drawn.contains)
    }

    private var resolved: AppSettings {
        AppSettings(quickTerminalSizePercent: quickTerminalSizePercent, hiddenInterfaceElements: hiddenInterfaceElements,
                    shownInterfaceElements: shownInterfaceElements, sessionInfoDisplay: sessionInfoDisplay, sidebarDensity: sidebarDensity)
    }

    public var hidden: Set<InterfaceElement> { resolved.resolvedHiddenInterfaceElements }
    public var infoDisplay: SessionInfoDisplay { resolved.effectiveSessionInfoDisplay }
    public var quickSizePercent: Int? { resolved.effectiveQuickTerminalSizePercent }
    public var dialog: DialogStyle {
        get { dialogStyle.flatMap(DialogStyle.init(rawValue:)) ?? .classic }
        set { dialogStyle = newValue == .classic ? nil : newValue.rawValue }
    }
    public var toolbar: ToolbarMode {
        get { toolbarMode.flatMap(ToolbarMode.init(rawValue:)) ?? .compact }
        set { toolbarMode = newValue == .compact ? nil : newValue.rawValue }
    }
    public var density: SidebarDensity {
        get { resolved.effectiveSidebarDensity }
        set { sidebarDensity = newValue == .standard ? nil : newValue.rawValue }
    }

    /// setVisible records `element` as shown or hidden, in the list its default leaves it out of, as macOS does.
    public mutating func setVisible(_ element: InterfaceElement, _ visible: Bool) {
        func toggled(_ list: [String]?, insert: Bool) -> [String]? {
            var names = Set(list ?? [])
            if insert { names.insert(element.rawValue) } else { names.remove(element.rawValue) }
            return names.isEmpty ? nil : names.sorted()
        }
        if element.hiddenByDefault {
            shownInterfaceElements = toggled(shownInterfaceElements, insert: visible)
        } else {
            hiddenInterfaceElements = toggled(hiddenInterfaceElements, insert: !visible)
        }
    }

    /// showsInfo is whether a sidebar draws its sessions' info lines: in its flagged view only, for `flagged`.
    public func showsInfo(flaggedView: Bool) -> Bool {
        switch infoDisplay {
        case .always: true
        case .flagged: flaggedView
        case .off: false
        }
    }
}
