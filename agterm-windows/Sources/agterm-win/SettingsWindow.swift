import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// SettingsWindow is agterm-win's Settings, in tabs as macOS agterm's: General (new sessions, closing, the mouse, the
/// remote.properties remotes whose agterm-server starts at launch), Appearance (themes and the font), Interface (title bar and
/// sidebar chrome, the quick terminal's size), Notifications, Agent Status and Key Mapping. An appearance change previews
/// on the terminals at once; Save keeps every change, Cancel and closing put back what was there when the window opened, as
/// the macOS theme picker previews, commits and cancels. Key Mapping's folder applies on Save too; Reload acts at once.
@MainActor
final class SettingsWindow {
    struct Values: Equatable {
        var appearance: Appearance
        var points: Float
        var notifications: NotificationSettings
        var general: GeneralSettings
        var interface = InterfaceSettings()
        var agentStatus = AgentStatusSettings()
        var keyMapping = KeyMappingSettings()
        var blockedStatusSound: String?
        /// serverAtLaunch are the remotes ticked to start their agterm-server at launch.
        var serverAtLaunch: Set<String> = []
        /// liveUnavailable is why this launch could not use Live sessions; shown, never edited.
        var liveUnavailable: String?
    }

    private(set) static var current: SettingsWindow?

    private let original: Values
    private let themes: [String]
    private let fonts: [String]
    private let distributions: [String]
    private let layouts: [InputLayoutLock.Layout]
    /// configDirectory is the Key Mapping folder Save keeps, nil for the default.
    private var configDirectory: String?
    private let preview: (Values) -> Void
    private let finish: (Values?) -> Void
    private var window: HWND?
    private var tabs: HWND?
    private var pages: [[HWND?]] = SettingsTab.allCases.map { _ in [] }
    private var font: HFONT?
    private var dpi: Int32 = 96
    /// placed are the controls and their rectangles in 96-DPI units, to lay out again when the DPI changes.
    private var placed: [(control: HWND, frame: RECT)] = []
    /// buddies are the up-down arrows and their edit boxes, which attach anew after a re-layout.
    private var buddies: [(arrows: HWND?, edit: HWND?)] = []
    private var loading = true
    /// statusColors are the Agent Status tab's picked colors as 0xRRGGBB, nil for a state's default.
    private var statusColors: [AgentStatus: UInt32] = [:]

    // UDM_SETBUDDY, UDM_SETRANGE32, UDM_SETPOS32, UDM_GETPOS32; TCM_INSERTITEMW, TCM_GETCURSEL; TCN_SELCHANGE
    private static let setBuddy = UINT(WM_USER + 105), setRange = UINT(WM_USER + 111), setPosition = UINT(WM_USER + 113),
                       getPosition = UINT(WM_USER + 114)
    private static let insertTab = UINT(0x133E), currentTab = UINT(0x130B), selectTab = UINT(0x130C)  // TCM_SETCURSEL
    fileprivate static let tabChanged = UINT(bitPattern: -551)

    private enum Control: Int32 {
        case theme = 101, follows, darkTheme, fontFamily, size, sizeArrows, banners, sound, unseenCount, flash
        case directory, customDirectory, placement, confirmClose, rightClickPastes, scrollLines, scrollArrows, restoreMode, flaggedLayout
        case installSkill, blockedSound, chooseDirectory, undoClose, attentionIndicator, clipboardWrite, sessionInfo, quickSize
        case activeColor, blockedColor, completedColor, activeShape, blockedShape, completedShape, statusReset, includesActive, resetStatus
        case inputLayout, configDirectory, chooseConfig, defaultConfig, keymapDiagnostics, reloadKeymap, inheritGhostty, linkOpenMode
        case confirmQuit, sidebarDensity, sidebarFontSize, sidebarFontArrows, interfaceFontSize, interfaceFontArrows
        case hooksDiagnostics, reloadHooks
    }

    // the check box for `distributions[index]` has this id plus the index
    private static let distributionBase: Int32 = 300
    // two a row, as many as the page holds; the menu starts any of them
    private static let serverBoxes = 8
    // the check box for an Interface element has this id plus the element's index in `InterfaceElement.allCases`
    static let elementBase: Int32 = 400
    /// navigationWidth is the left column the tabs are listed in, in points.
    private static let navigationWidth: Int32 = 144

    private static let directories: [(AppSettings.NewSessionDirectory, String)] = [
        (.home, "Your home folder"), (.currentSession, "The selected session's folder"), (.custom, "This folder"),
    ]
    private static let placements: [(AppSettings.NewSessionPlacement, String)] = [
        (.end, "At the end of the list"), (.afterCurrent, "Right after the selected session"),
    ]
    private static let flaggedLayouts: [(FlaggedViewLayout, String)] = [
        (.flat, "Flat list"), (.plain, "Flat list, names only"), (.tree, "Workspace tree"),
    ]
    private static let statusResets: [(StatusReset, String)] = [(.firstKey, "On first key"), (.enter, "On Enter"), (.never, "Disabled")]
    private static let statusControls: [(AgentStatus, color: Control, shape: Control)] = [
        (.active, .activeColor, .activeShape), (.blocked, .blockedColor, .blockedShape), (.completed, .completedColor, .completedShape),
    ]
    private static let clipboardWrites: [(ClipboardWriteMode, String)] = [(.allow, "Allow"), (.ask, "Ask first"), (.deny, "Never")]
    private static let linkOpenModes: [(LinkOpenMode, String)] = [
        (.browser, "Browser"), (.overlay, "Session overlay"), (.overlay95, "Session overlay at 95%"),
        (.overlay75, "Session overlay at 75%"), (.overlay50, "Session overlay at 50%"),
    ]
    // Re-run commands joins once agterm-win reads a pane's foreground command
    private static let restoreModes: [RestoreMode] = [.none, .rerun, .live]

    /// show opens Settings over `owner`, or brings an open one to the front. `finish` gets the kept values, nil for a
    /// cancel.
    static func show(owner: HWND?, values: Values, themes: [String], fonts: [String], distributions: [String], tab: SettingsTab = .general,
                     preview: @escaping (Values) -> Void, finish: @escaping (Values?) -> Void) {
        if let open = current, let window = open.window {
            open.select(tab)
            SetForegroundWindow(window)
            return
        }
        let settings = SettingsWindow(values: values, themes: themes, fonts: fonts, distributions: distributions, preview: preview, finish: finish)
        current = settings
        settings.create(owner: owner)
        settings.select(tab)
    }

    /// select shows `tab`, as a click on it does.
    private func select(_ tab: SettingsTab) {
        let index = SettingsTab.allCases.firstIndex(of: tab) ?? 0
        SendMessageW(tabs, Self.selectTab, WPARAM(index), 0)
        showPage()
    }

    private init(values: Values, themes: [String], fonts: [String], distributions: [String], preview: @escaping (Values) -> Void,
                 finish: @escaping (Values?) -> Void) {
        original = values
        self.themes = themes
        self.fonts = fonts
        self.distributions = distributions
        layouts = InputLayoutLock.layouts
        configDirectory = values.keyMapping.configDirectory
        self.preview = preview
        self.finish = finish
    }

    var handle: HWND? { window }

    /// applyChrome recolors the open window after the chrome palette changed.
    func applyChrome() {
        if let window { nt_skin_window(UnsafeMutableRawPointer(window)) }
    }

    private func create(owner: HWND?) {
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-settings".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = settingsWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)) // IDC_ARROW
            windowClass.hIcon = LoadIconW(instance, UnsafePointer<WCHAR>(bitPattern: 1))
            windowClass.hbrBackground = HBRUSH(bitPattern: Int(COLOR_BTNFACE + 1))
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        let dpi = Int32(owner.map { GetDpiForWindow($0) } ?? GetDpiForSystem())
        self.dpi = dpi
        let scaled = { (value: Int32) in MulDiv(value, dpi, 96) }
        var frame = RECT(left: 0, top: 0, right: scaled(520 + Self.navigationWidth), bottom: scaled(616))
        let style = DWORD(WS_OVERLAPPED) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU)
        AdjustWindowRectExForDpi(&frame, style, false, 0, UINT(dpi))
        var ownerFrame = RECT()
        if let owner { GetWindowRect(owner, &ownerFrame) }
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let x = owner == nil ? CW_USEDEFAULT : ownerFrame.left + (ownerFrame.right - ownerFrame.left - width) / 2
        let y = owner == nil ? CW_USEDEFAULT : ownerFrame.top + (ownerFrame.bottom - ownerFrame.top - height) / 2
        guard let window = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME) | DWORD(WS_EX_CONTROLPARENT), className,
                                           Array("agterm Settings".utf16) + [0], style, x, y, width, height, owner, nil, instance, nil) else {
            log("settings: CreateWindowExW failed: \(GetLastError())")
            Self.current = nil
            return
        }
        self.window = window
        nt_window_icons(UnsafeMutableRawPointer(window))
        font = Self.font(dpi: dpi)

        let skinned = nt_skin_controls_begin()
        var page = -1
        func add(_ className: String, _ text: String, _ style: Int32, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32,
                 id: Int32 = 0, exStyle: Int32 = 0) -> HWND? {
            let visible = page <= 0 ? DWORD(WS_VISIBLE) : 0
            // everything but the navigation column sits to its right
            let left = className == "SysTabControl32" ? x : x + Self.navigationWidth
            let child = CreateWindowExW(DWORD(exStyle), Array(className.utf16) + [0], Array(text.utf16) + [0],
                                        DWORD(WS_CHILD) | visible | DWORD(bitPattern: style),
                                        scaled(left), scaled(y), scaled(width), scaled(height), window, HMENU(bitPattern: Int(id)), instance, nil)
            SendMessageW(child, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: font))), 1)
            if let child, width > 0 { placed.append((child, RECT(left: left, top: y, right: left + width, bottom: y + height))) }
            if page >= 0 { pages[page].append(child) }
            return child
        }
        let tab = Int32(WS_TABSTOP), checkbox = Int32(BS_AUTOCHECKBOX) | Int32(WS_TABSTOP)
        let list = Int32(CBS_DROPDOWNLIST) | Int32(WS_VSCROLL) | tab
        // the tab control is NativeSkin's navigation list; TCS_MULTILINE keeps it from adding scroll arrows of its own
        tabs = add("SysTabControl32", "", Int32(WS_CLIPSIBLINGS) | Int32(TCS_MULTILINE) | tab, 0, 0, Self.navigationWidth + 4, 616)
        for (index, tab) in SettingsTab.allCases.enumerated() { addTab(tab.title, at: index) }

        page = 0
        _ = add("STATIC", "New sessions open in", 0, 28, 48, 300, 18)
        let directory = add("COMBOBOX", "", list, 28, 68, 300, 200, id: Control.directory.rawValue)
        let custom = add("EDIT", original.general.newSessionCustomDirectory ?? "", Int32(ES_AUTOHSCROLL) | tab, 28, 100, 368, 24,
                         id: Control.customDirectory.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        let choose = add("BUTTON", "Choose…", Int32(BS_PUSHBUTTON) | tab, 404, 99, 88, 26, id: Control.chooseDirectory.rawValue)
        _ = add("STATIC", "New sessions go", 0, 28, 136, 300, 18)
        let placement = add("COMBOBOX", "", list, 28, 156, 300, 200, id: Control.placement.rawValue)
        _ = add("STATIC", "Flagged view layout", 0, 340, 136, 152, 18)
        let flaggedLayout = add("COMBOBOX", "", list, 340, 156, 152, 200, id: Control.flaggedLayout.rawValue)
        _ = add("STATIC", "Restore sessions", 0, 28, 192, 300, 18)
        let restore = add("COMBOBOX", "", list, 28, 212, 220, 200, id: Control.restoreMode.rawValue)
        let restoreHint = ["Changes apply after restarting agterm.", original.liveUnavailable].compactMap { $0 }.joined(separator: " ")
        _ = add("STATIC", restoreHint, 0, 260, 208, 232, 40)
        let confirmClose = add("BUTTON", "Ask before closing a session", checkbox, 28, 252, 232, 22, id: Control.confirmClose.rawValue)
        let confirmQuit = add("BUTTON", "Confirm before quitting", checkbox, 272, 252, 220, 22, id: Control.confirmQuit.rawValue)
        let undoClose = add("BUTTON", "Allow undo after closing sessions and workspaces", checkbox, 28, 276, 464, 22,
                            id: Control.undoClose.rawValue)
        let rightClick = add("BUTTON", "Right-click pastes (Shift+right-click opens the menu)", checkbox, 28, 300, 464, 22,
                             id: Control.rightClickPastes.rawValue)
        let inheritGhostty = add("BUTTON", "Use my global Ghostty config (~/.config/ghostty/config)", checkbox, 28, 324, 464, 22,
                                 id: Control.inheritGhostty.rawValue)
        _ = add("STATIC", "A mouse wheel notch scrolls this many lines", 0, 28, 356, 264, 18)
        _ = add("STATIC", "Programs may set the clipboard", 0, 300, 356, 192, 18)
        let clipboardWrite = add("COMBOBOX", "", list, 300, 376, 192, 200, id: Control.clipboardWrite.rawValue)
        let lines = add("EDIT", "", Int32(ES_NUMBER) | tab, 28, 376, 60, 24, id: Control.scrollLines.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        let lineArrows = add("msctls_updown32", "", Int32(UDS_SETBUDDYINT) | Int32(UDS_ALIGNRIGHT) | Int32(UDS_ARROWKEYS), 0, 0, 0, 0,
                             id: Control.scrollArrows.rawValue)
        _ = add("STATIC", "Open links in", 0, 28, 416, 100, 18)
        let linkOpenMode = add("COMBOBOX", "", list, 132, 412, 220, 200, id: Control.linkOpenMode.rawValue)
        _ = add("STATIC", "Start agterm-server at launch in", 0, 28, 448, 464, 18)
        let serverBoxes = distributions.prefix(Self.serverBoxes).enumerated().map { index, distribution in
            add("BUTTON", distribution, checkbox, 28 + Int32(index % 2) * 244, 470 + Int32(index / 2) * 24, 220, 22,
                id: Self.distributionBase + Int32(index))
        }
        if distributions.isEmpty { _ = add("STATIC", "remote.properties defines no remotes.", 0, 28, 470, 464, 18) }

        page = 1
        _ = add("STATIC", "Theme", 0, 28, 48, 220, 18)
        let themeList = add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(WS_VSCROLL) | Int32(WS_BORDER) | tab, 28, 68, 220, 230,
                            id: Control.theme.rawValue)
        _ = add("STATIC", "Dark mode theme", 0, 272, 48, 220, 18)
        let darkList = add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(WS_VSCROLL) | Int32(WS_BORDER) | tab, 272, 68, 220, 230,
                           id: Control.darkTheme.rawValue)
        let follows = add("BUTTON", "Follow Windows light and dark mode", checkbox, 28, 304, 464, 22, id: Control.follows.rawValue)
        _ = add("STATIC", "Font", 0, 28, 338, 300, 18)
        let fontBox = add("COMBOBOX", "", list, 28, 358, 300, 300, id: Control.fontFamily.rawValue)
        _ = add("STATIC", "Size", 0, 352, 338, 140, 18)
        let size = add("EDIT", "", Int32(ES_NUMBER) | tab, 352, 358, 80, 24, id: Control.size.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        let arrows = add("msctls_updown32", "", Int32(UDS_SETBUDDYINT) | Int32(UDS_ALIGNRIGHT) | Int32(UDS_ARROWKEYS), 0, 0, 0, 0,
                         id: Control.sizeArrows.rawValue)
        _ = add("STATIC", "Sidebar density", 0, 28, 402, 120, 18)
        let density = add("COMBOBOX", "", list, 152, 398, 180, 200, id: Control.sidebarDensity.rawValue)
        _ = add("STATIC", "Sidebar font size", 0, 28, 444, 220, 18)
        let sidebarSize = add("EDIT", "", Int32(ES_NUMBER) | tab, 28, 464, 80, 24, id: Control.sidebarFontSize.rawValue,
                              exStyle: Int32(WS_EX_CLIENTEDGE))
        let sidebarArrows = add("msctls_updown32", "", Int32(UDS_SETBUDDYINT) | Int32(UDS_ALIGNRIGHT) | Int32(UDS_ARROWKEYS), 0, 0, 0, 0,
                                id: Control.sidebarFontArrows.rawValue)
        _ = add("STATIC", "Palette and switcher font size", 0, 272, 444, 220, 18)
        let interfaceSize = add("EDIT", "", Int32(ES_NUMBER) | tab, 272, 464, 80, 24, id: Control.interfaceFontSize.rawValue,
                                exStyle: Int32(WS_EX_CLIENTEDGE))
        let interfaceArrows = add("msctls_updown32", "", Int32(UDS_SETBUDDYINT) | Int32(UDS_ALIGNRIGHT) | Int32(UDS_ARROWKEYS), 0, 0, 0, 0,
                                  id: Control.interfaceFontArrows.rawValue)

        page = 2
        func elementBoxes(_ title: String, _ section: InterfaceElement.Section, top: Int32) -> Int32 {
            _ = add("STATIC", title, 0, 28, top, 464, 18)
            let elements = InterfaceSettings.elements(in: section)
            for (index, element) in elements.enumerated() {
                let box = add("BUTTON", element.displayName, checkbox, 28 + Int32(index % 2) * 244, top + 22 + Int32(index / 2) * 24, 220, 22,
                              id: Self.elementId(element))
                check(box, !original.interface.hidden.contains(element))
            }
            return top + 22 + Int32((elements.count + 1) / 2) * 24
        }
        let sidebarTop = elementBoxes("Title Bar", .titleBar, top: 48) + 16
        let infoTop = elementBoxes("Sidebar", .sidebar, top: sidebarTop) + 8
        _ = add("STATIC", "Session info", 0, 28, infoTop + 4, 120, 18)
        let sessionInfo = add("COMBOBOX", "", list, 152, infoTop, 220, 200, id: Control.sessionInfo.rawValue)
        _ = add("STATIC", "Quick Terminal", 0, 28, infoTop + 52, 464, 18)
        _ = add("STATIC", "Size", 0, 28, infoTop + 78, 120, 18)
        let quickSize = add("COMBOBOX", "", list, 152, infoTop + 74, 220, 200, id: Control.quickSize.rawValue)

        page = 3
        let banners = add("BUTTON", "Show Windows notifications", checkbox, 28, 48, 230, 22, id: Control.banners.rawValue)
        let sound = add("BUTTON", "Play the notification sound", checkbox, 28, 74, 230, 22, id: Control.sound.rawValue)
        let unseen = add("BUTTON", "Count notifications beside a session's \u{25CF}", checkbox, 28, 100, 464, 22,
                         id: Control.unseenCount.rawValue)
        let attention = add("BUTTON", "Show attention indicator", checkbox, 28, 126, 464, 22, id: Control.attentionIndicator.rawValue)
        _ = add("STATIC", "Flash the taskbar button", 0, 272, 48, 220, 18)
        let flash = add("COMBOBOX", "", list, 272, 68, 220, 200, id: Control.flash.rawValue)

        page = 4
        _ = add("STATIC", "Agent skill", 0, 28, 48, 464, 18)
        _ = add("STATIC", "Teaches Claude Code and Codex to drive agterm with agtermctl. Installs into each agent's skills folder "
                + "and leaves a same-named skill of your own alone.", 0, 28, 70, 464, 36)
        _ = add("BUTTON", "Install Agent Skill\u{2026}", Int32(BS_PUSHBUTTON) | tab, 28, 112, 180, 28, id: Control.installSkill.rawValue)
        _ = add("STATIC", "Colors and Shapes", 0, 28, 160, 464, 18)
        for (index, (status, color, shape)) in Self.statusControls.enumerated() {
            let top = 184 + Int32(index) * 30
            _ = add("STATIC", status.rawValue.capitalized, 0, 28, top + 4, 120, 18)
            _ = add("BUTTON", "", Int32(BS_PUSHBUTTON) | tab, 152, top, 100, 26, id: color.rawValue)
            let shapes = add("COMBOBOX", "", list, 264, top + 1, 160, 300, id: shape.rawValue)
            StatusShape.allCases.forEach { addString("\(StatusGlyph.character($0))  \($0.displayName)", to: shapes, message: CB_ADDSTRING) }
            SendMessageW(shapes, UINT(CB_SETCURSEL), WPARAM(StatusShape.allCases.firstIndex(of: original.agentStatus.shape(status)) ?? 0), 0)
        }
        _ = add("STATIC", "Sound", 0, 28, 284, 464, 18)
        _ = add("STATIC", "Blocked sound", 0, 28, 310, 120, 18)
        let blockedSound = add("COMBOBOX", "", list, 152, 306, 220, 300, id: Control.blockedSound.rawValue)
        _ = add("STATIC", "Typing", 0, 28, 350, 464, 18)
        _ = add("STATIC", "Status reset", 0, 28, 376, 120, 18)
        let statusReset = add("COMBOBOX", "", list, 152, 372, 220, 200, id: Control.statusReset.rawValue)
        _ = add("STATIC", "Navigation", 0, 28, 416, 464, 18)
        let includesActive = add("BUTTON", "Attention navigation includes active sessions", checkbox, 28, 438, 464, 22,
                                 id: Control.includesActive.rawValue)
        _ = add("BUTTON", "Reset to defaults", Int32(BS_PUSHBUTTON) | tab, 28, 478, 140, 28, id: Control.resetStatus.rawValue)

        page = 5
        _ = add("STATIC", "Keyboard Layout", 0, 28, 48, 464, 18)
        _ = add("STATIC", "Lock in agterm", 0, 28, 74, 120, 18)
        let inputLayout = add("COMBOBOX", "", list, 152, 70, 340, 300, id: Control.inputLayout.rawValue)
        _ = add("STATIC", "Config Directory", 0, 28, 116, 464, 18)
        _ = add("EDIT", "", Int32(ES_AUTOHSCROLL) | Int32(ES_READONLY) | tab, 28, 138, 464, 24, id: Control.configDirectory.rawValue,
                exStyle: Int32(WS_EX_CLIENTEDGE))
        _ = add("BUTTON", "Choose\u{2026}", Int32(BS_PUSHBUTTON) | tab, 28, 170, 92, 26, id: Control.chooseConfig.rawValue)
        _ = add("BUTTON", "Use Default", Int32(BS_PUSHBUTTON) | tab, 128, 170, 100, 26, id: Control.defaultConfig.rawValue)
        _ = add("STATIC", "The folder holding keymap.conf, hooks.conf, profiles.properties, remote.properties and "
                + "restore-denylist.conf. Changing it reloads the keymap, hooks and remote commands.", 0, 28, 204, 464, 36)
        _ = add("STATIC", "Diagnostics", 0, 28, 248, 464, 18)
        _ = add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | tab, 28, 270, 464, 92,
                id: Control.keymapDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        _ = add("BUTTON", "Reload", Int32(BS_PUSHBUTTON) | tab, 28, 368, 92, 28, id: Control.reloadKeymap.rawValue)
        _ = add("STATIC", "Hooks", 0, 28, 408, 464, 18)
        _ = add("EDIT", "", Int32(ES_MULTILINE) | Int32(ES_READONLY) | Int32(WS_VSCROLL) | tab, 28, 430, 464, 72,
                id: Control.hooksDiagnostics.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        _ = add("BUTTON", "Reload", Int32(BS_PUSHBUTTON) | tab, 28, 508, 92, 28, id: Control.reloadHooks.rawValue)

        page = -1
        _ = add("BUTTON", "Save", Int32(BS_DEFPUSHBUTTON) | tab, 316, 576, 92, 28, id: Int32(IDOK))
        _ = add("BUTTON", "Cancel", Int32(BS_PUSHBUTTON) | tab, 416, 576, 92, 28, id: Int32(IDCANCEL))
        nt_skin_controls_end(skinned)

        let general = original.general
        Self.directories.forEach { addString($0.1, to: directory, message: CB_ADDSTRING) }
        SendMessageW(directory, UINT(CB_SETCURSEL), WPARAM(Self.directories.firstIndex { $0.0 == general.directory } ?? 0), 0)
        EnableWindow(custom, general.directory == .custom ? true : false)
        EnableWindow(choose, general.directory == .custom ? true : false)
        Self.placements.forEach { addString($0.1, to: placement, message: CB_ADDSTRING) }
        SendMessageW(placement, UINT(CB_SETCURSEL), WPARAM(Self.placements.firstIndex { $0.0 == general.placement } ?? 0), 0)
        Self.flaggedLayouts.forEach { addString($0.1, to: flaggedLayout, message: CB_ADDSTRING) }
        SendMessageW(flaggedLayout, UINT(CB_SETCURSEL), WPARAM(Self.flaggedLayouts.firstIndex { $0.0 == general.flaggedLayout } ?? 0), 0)
        Self.restoreModes.forEach { addString($0.displayName, to: restore, message: CB_ADDSTRING) }
        SendMessageW(restore, UINT(CB_SETCURSEL), WPARAM(Self.restoreModes.firstIndex(of: general.restoreMode) ?? 0), 0)
        Self.clipboardWrites.forEach { addString($0.1, to: clipboardWrite, message: CB_ADDSTRING) }
        SendMessageW(clipboardWrite, UINT(CB_SETCURSEL), WPARAM(Self.clipboardWrites.firstIndex { $0.0 == general.clipboardWrite } ?? 0), 0)
        Self.linkOpenModes.forEach { addString($0.1, to: linkOpenMode, message: CB_ADDSTRING) }
        SendMessageW(linkOpenMode, UINT(CB_SETCURSEL),
                     WPARAM(Self.linkOpenModes.firstIndex { $0.0 == general.effectiveLinkOpenMode } ?? 0), 0)
        check(confirmClose, general.confirmCloseSession)
        check(confirmQuit, general.asksBeforeQuit)
        check(undoClose, general.undoClose)
        check(rightClick, general.rightClickPastes)
        check(inheritGhostty, general.inheritsGlobalGhosttyConfig)
        buddy(lineArrows, lines, range: GeneralSettings.scrollLineRange.lowerBound...GeneralSettings.scrollLineRange.upperBound,
              value: general.scrollLines)
        for (box, distribution) in zip(serverBoxes, distributions) { check(box, original.serverAtLaunch.contains(distribution)) }

        let rows = ["Default"] + themes
        for box in [themeList, darkList] { rows.forEach { addString($0, to: box, message: LB_ADDSTRING) } }
        select(original.appearance.theme, in: themeList)
        select(original.appearance.darkTheme ?? original.appearance.theme, in: darkList)
        check(follows, original.appearance.followsSystem)
        EnableWindow(darkList, original.appearance.followsSystem ? true : false)
        (["Default (Cascadia Mono)"] + fonts).forEach { addString($0, to: fontBox, message: CB_ADDSTRING) }
        let fontIndex = original.appearance.fontFamily.flatMap { fonts.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        SendMessageW(fontBox, UINT(CB_SETCURSEL), WPARAM(fontIndex), 0)
        buddy(arrows, size, range: Int(NativeMenu.pointRange.lowerBound)...Int(NativeMenu.pointRange.upperBound),
              value: Int(original.points.rounded()))
        buddy(sidebarArrows, sidebarSize, range: Int(AppSettings.sidebarFontSizeRange.lowerBound)...Int(AppSettings.sidebarFontSizeRange.upperBound),
              value: Int(original.appearance.effectiveSidebarFontSize.rounded()))
        buddy(interfaceArrows, interfaceSize,
              range: Int(AppSettings.interfaceFontSizeRange.lowerBound)...Int(AppSettings.interfaceFontSizeRange.upperBound),
              value: Int(original.appearance.effectiveInterfaceFontSize.rounded()))

        SessionInfoDisplay.allCases.forEach { addString($0.displayName, to: sessionInfo, message: CB_ADDSTRING) }
        SendMessageW(sessionInfo, UINT(CB_SETCURSEL), WPARAM(SessionInfoDisplay.allCases.firstIndex(of: original.interface.infoDisplay) ?? 0), 0)
        (["Default"] + QuickTerminalMetrics.sizePercentChoices.map { "\($0)% of screen" }).forEach { addString($0, to: quickSize, message: CB_ADDSTRING) }
        let quickRow = original.interface.quickSizePercent.flatMap { QuickTerminalMetrics.sizePercentChoices.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        SendMessageW(quickSize, UINT(CB_SETCURSEL), WPARAM(quickRow), 0)
        SidebarDensity.allCases.forEach { addString($0.displayName, to: density, message: CB_ADDSTRING) }
        SendMessageW(density, UINT(CB_SETCURSEL), WPARAM(SidebarDensity.allCases.firstIndex(of: original.interface.density) ?? 0), 0)

        let notifications = original.notifications
        check(banners, notifications.banners)
        check(sound, notifications.sound)
        check(unseen, notifications.unseenCount)
        check(attention, notifications.attentionIndicator)
        EnableWindow(sound, notifications.banners ? true : false)
        TaskbarFlash.allCases.forEach { addString($0.title, to: flash, message: CB_ADDSTRING) }
        SendMessageW(flash, UINT(CB_SETCURSEL), WPARAM(TaskbarFlash.allCases.firstIndex(of: notifications.flash) ?? 0), 0)
        (["None"] + StatusSound.names.map(\.name)).forEach { addString($0, to: blockedSound, message: CB_ADDSTRING) }
        let soundRow = original.blockedStatusSound.flatMap { name in StatusSound.names.firstIndex { $0.name == name } }.map { $0 + 1 } ?? 0
        SendMessageW(blockedSound, UINT(CB_SETCURSEL), WPARAM(soundRow), 0)
        for status in AgentStatusSettings.states {
            if original.agentStatus.hasColor(status) { statusColors[status] = original.agentStatus.rgb(status) }
            showColor(status)
        }
        Self.statusResets.forEach { addString($0.1, to: statusReset, message: CB_ADDSTRING) }
        SendMessageW(statusReset, UINT(CB_SETCURSEL), WPARAM(Self.statusResets.firstIndex { $0.0 == original.agentStatus.reset } ?? 0), 0)
        check(includesActive, original.agentStatus.includesActive)
        (["Off"] + layoutRows.map(\.name)).forEach { addString($0, to: inputLayout, message: CB_ADDSTRING) }
        let layoutRow = original.keyMapping.terminalInputSource.flatMap { id in layoutRows.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        SendMessageW(inputLayout, UINT(CB_SETCURSEL), WPARAM(layoutRow), 0)
        showKeymap()
        applyChrome()
        loading = false
        ShowWindow(window, SW_SHOW)
        SetFocus(tabs)
    }

    private static func font(dpi: Int32) -> HFONT? {
        CreateFontW(-MulDiv(9, dpi, 72), 0, 0, 0, FW_NORMAL, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                    DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY), DWORD(DEFAULT_PITCH), Array("Segoe UI".utf16) + [0])
    }

    /// dpiChanged lays the window out again at `newDPI`, after a move to a monitor with another scale.
    fileprivate func dpiChanged(_ newDPI: UInt32, suggested: RECT) {
        guard let window else { return }
        dpi = Int32(newDPI)
        let previous = font
        font = Self.font(dpi: dpi)
        SetWindowPos(window, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        nt_window_icons(UnsafeMutableRawPointer(window))
        for (control, frame) in placed {
            SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: font))), 0)
            MoveWindow(control, MulDiv(frame.left, dpi, 96), MulDiv(frame.top, dpi, 96), MulDiv(frame.right - frame.left, dpi, 96),
                       MulDiv(frame.bottom - frame.top, dpi, 96), true)
        }
        // UDS_ALIGNRIGHT narrows the edit box and puts the arrows beside it only when the buddy is set
        for (arrows, edit) in buddies { SendMessageW(arrows, Self.setBuddy, WPARAM(UInt(bitPattern: Int(bitPattern: edit))), 0) }
        if let previous { DeleteObject(previous) }
        InvalidateRect(window, nil, true)
    }

    private func addTab(_ title: String, at index: Int) {
        var text = Array(title.utf16) + [0]
        text.withUnsafeMutableBufferPointer { buffer in
            var item = TCITEMW()
            item.mask = UINT(TCIF_TEXT)
            item.pszText = buffer.baseAddress
            withUnsafeMutablePointer(to: &item) { _ = SendMessageW(tabs, Self.insertTab, WPARAM(index), LPARAM(Int(bitPattern: $0))) }
        }
    }

    /// showPage shows the selected tab's controls and hides the others'.
    fileprivate func showPage() {
        let selected = Int(SendMessageW(tabs, Self.currentTab, 0, 0))
        for (index, controls) in pages.enumerated() {
            for control in controls { ShowWindow(control, index == selected ? SW_SHOW : SW_HIDE) }
        }
    }

    private func addString(_ text: String, to control: HWND?, message: Int32) {
        let units = Array(text.utf16) + [0]
        units.withUnsafeBufferPointer { _ = SendMessageW(control, UINT(message), 0, LPARAM(Int(bitPattern: $0.baseAddress))) }
    }

    private func check(_ control: HWND?, _ on: Bool) {
        SendMessageW(control, UINT(BM_SETCHECK), WPARAM(on ? BST_CHECKED : BST_UNCHECKED), 0)
    }

    private func buddy(_ arrows: HWND?, _ edit: HWND?, range: ClosedRange<Int>, value: Int) {
        buddies.append((arrows, edit))
        SendMessageW(arrows, Self.setBuddy, WPARAM(UInt(bitPattern: Int(bitPattern: edit))), 0)
        SendMessageW(arrows, Self.setRange, WPARAM(range.lowerBound), LPARAM(range.upperBound))
        SendMessageW(arrows, Self.setPosition, 0, LPARAM(value))
    }

    /// select picks `theme`'s row, Default for nil or a theme no longer installed.
    private func select(_ theme: String?, in list: HWND?) {
        let index = theme.flatMap { themes.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        SendMessageW(list, UINT(LB_SETCURSEL), WPARAM(index), 0)
    }

    private func item(_ control: Control) -> HWND? { GetDlgItem(window, control.rawValue) }

    static func elementId(_ element: InterfaceElement) -> Int32 {
        elementBase + Int32(InterfaceElement.allCases.firstIndex(of: element) ?? 0)
    }

    private func checked(_ control: Control) -> Bool { SendMessageW(item(control), UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED) }

    private func row(_ control: Control, list: Bool = false) -> Int {
        Int(SendMessageW(item(control), UINT(list ? LB_GETCURSEL : CB_GETCURSEL), 0, 0))
    }

    private func text(_ control: Control) -> String {
        var units = [UInt16](repeating: 0, count: 1024)
        let count = GetWindowTextW(item(control), &units, Int32(units.count))
        return String(decoding: units.prefix(Int(count)), as: UTF16.self)
    }

    /// values reads the controls; a theme row past Default names `themes[row - 1]`.
    private var values: Values {
        let theme = { (row: Int) in row > 0 && row <= self.themes.count ? self.themes[row - 1] : nil }
        let follows = checked(.follows)
        let fontRow = row(.fontFamily)
        let points = Float(Int32(truncatingIfNeeded: SendMessageW(item(.sizeArrows), Self.getPosition, 0, 0)))
        let position = { (arrows: Control) in Double(Int32(truncatingIfNeeded: SendMessageW(self.item(arrows), Self.getPosition, 0, 0))) }
        let sidebarSize = AppSettings.clampSidebarFontSize(position(.sidebarFontArrows))
        let interfaceSize = AppSettings.clampInterfaceFontSize(position(.interfaceFontArrows))
        let appearance = Appearance(theme: theme(row(.theme, list: true)), darkTheme: follows ? theme(row(.darkTheme, list: true)) : nil,
                                    followsSystem: follows, fontFamily: fontRow > 0 && fontRow <= fonts.count ? fonts[fontRow - 1] : nil,
                                    sidebarFontSize: Appearance.stored(fontSize: sidebarSize, default: AppSettings.defaultSidebarFontSize),
                                    interfaceFontSize: Appearance.stored(fontSize: interfaceSize, default: AppSettings.defaultInterfaceFontSize))
        let flashRow = row(.flash)
        let notifications = NotificationSettings(banners: checked(.banners), sound: checked(.sound),
                                                 flash: TaskbarFlash.allCases.indices.contains(flashRow) ? TaskbarFlash.allCases[flashRow] : .untilFocused,
                                                 unseenCount: checked(.unseenCount), attentionIndicator: checked(.attentionIndicator))
        var general = original.general
        let directoryRow = row(.directory), placementRow = row(.placement)
        general.newSessionDirectory = Self.directories.indices.contains(directoryRow) ? Self.directories[directoryRow].0.rawValue : nil
        let custom = text(.customDirectory).trimmingCharacters(in: .whitespaces)
        general.newSessionCustomDirectory = custom.isEmpty ? nil : custom
        general.newSessionPlacement = Self.placements.indices.contains(placementRow) ? Self.placements[placementRow].0.rawValue : nil
        let layoutRow = row(.flaggedLayout)
        let layout = Self.flaggedLayouts.indices.contains(layoutRow) ? Self.flaggedLayouts[layoutRow].0 : .flat
        general.flaggedViewLayout = layout == .flat ? nil : layout.rawValue
        let restoreRow = row(.restoreMode)
        general.restoreMode = Self.restoreModes.indices.contains(restoreRow) ? Self.restoreModes[restoreRow] : .none
        let clipboardRow = row(.clipboardWrite)
        general.clipboardWrite = Self.clipboardWrites.indices.contains(clipboardRow) ? Self.clipboardWrites[clipboardRow].0 : .allow
        let linkRow = row(.linkOpenMode)
        let link = Self.linkOpenModes.indices.contains(linkRow) ? Self.linkOpenModes[linkRow].0 : .browser
        general.linkOpenMode = link == .browser ? nil : link.rawValue
        general.confirmCloseSession = checked(.confirmClose)
        general.confirmQuit = checked(.confirmQuit) ? nil : false
        general.undoClose = checked(.undoClose)
        general.rightClickPastes = checked(.rightClickPastes)
        general.inheritGlobalGhosttyConfig = checked(.inheritGhostty) ? true : nil
        let lines = Int(Int32(truncatingIfNeeded: SendMessageW(item(.scrollArrows), Self.getPosition, 0, 0)))
        general.scrollLines = min(max(lines, GeneralSettings.scrollLineRange.lowerBound), GeneralSettings.scrollLineRange.upperBound)
        var interface = original.interface
        for element in InterfaceSettings.elements(in: .titleBar) + InterfaceSettings.elements(in: .sidebar) {
            interface.setVisible(element, SendMessageW(GetDlgItem(window, Self.elementId(element)), UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED))
        }
        let infoRow = row(.sessionInfo)
        let info = SessionInfoDisplay.allCases.indices.contains(infoRow) ? SessionInfoDisplay.allCases[infoRow] : .always
        interface.sessionInfoDisplay = info == .always ? nil : info.rawValue
        let quickRow = row(.quickSize)
        interface.quickTerminalSizePercent = QuickTerminalMetrics.sizePercentChoices.indices.contains(quickRow - 1)
            ? QuickTerminalMetrics.sizePercentChoices[quickRow - 1] : nil
        let densityRow = row(.sidebarDensity)
        interface.density = SidebarDensity.allCases.indices.contains(densityRow) ? SidebarDensity.allCases[densityRow] : .standard
        let serverAtLaunch = distributions.prefix(Self.serverBoxes).enumerated().filter { index, _ in
            SendMessageW(GetDlgItem(self.window, Self.distributionBase + Int32(index)), UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED)
        }.map(\.element)
        return Values(appearance: appearance, points: min(max(points, NativeMenu.pointRange.lowerBound), NativeMenu.pointRange.upperBound),
                      notifications: notifications, general: general, interface: interface, agentStatus: agentStatus,
                      keyMapping: keyMapping, blockedStatusSound: blockedSoundName,
                      serverAtLaunch: Set(serverAtLaunch))
    }

    /// agentStatus reads the Agent Status tab's glyph, typing and navigation controls.
    private var agentStatus: AgentStatusSettings {
        var settings = original.agentStatus
        for (status, _, shape) in Self.statusControls {
            let shapeRow = row(shape)
            settings.set(status, rgb: statusColors[status],
                         shape: StatusShape.allCases.indices.contains(shapeRow) ? StatusShape.allCases[shapeRow] : .circle)
        }
        let resetRow = row(.statusReset)
        let reset = Self.statusResets.indices.contains(resetRow) ? Self.statusResets[resetRow].0 : .firstKey
        settings.statusReset = reset == .firstKey ? nil : reset.rawValue
        settings.attentionIncludesActive = checked(.includesActive) ? true : nil
        return settings
    }

    /// showColor writes `status`'s color on its button as macOS's color well shows it, its hex value.
    private func showColor(_ status: AgentStatus) {
        guard let control = Self.statusControls.first(where: { $0.0 == status })?.color else { return }
        let rgb = statusColors[status] ?? AgentStatusSettings().rgb(status) ?? 0
        SetWindowTextW(item(control), Array(String(format: "#%06X", rgb).utf16) + [0])
    }

    /// pickColor opens the system color dialog on `status`'s color and keeps what it returns.
    private func pickColor(_ status: AgentStatus) {
        let rgb = statusColors[status] ?? AgentStatusSettings().rgb(status) ?? 0
        var custom = [COLORREF](repeating: 0xFFFFFF, count: 16)
        var dialog = CHOOSECOLORW()
        dialog.lStructSize = DWORD(MemoryLayout<CHOOSECOLORW>.size)
        dialog.hwndOwner = window
        dialog.rgbResult = COLORREF((rgb & 0xFF) << 16 | (rgb & 0xFF00) | (rgb >> 16) & 0xFF)
        dialog.Flags = DWORD(CC_RGBINIT | CC_FULLOPEN)
        let picked = custom.withUnsafeMutableBufferPointer { colors in
            dialog.lpCustColors = colors.baseAddress
            return ChooseColorW(&dialog)
        }
        guard picked else { return }
        let chosen = UInt32(dialog.rgbResult)
        statusColors[status] = (chosen & 0xFF) << 16 | (chosen & 0xFF00) | (chosen >> 16) & 0xFF
        showColor(status)
    }

    /// resetAgentStatus puts the glyphs, typing and navigation controls back to macOS's defaults, as its Reset does.
    private func resetAgentStatus() {
        statusColors = [:]
        for (status, _, shape) in Self.statusControls {
            showColor(status)
            SendMessageW(item(shape), UINT(CB_SETCURSEL), WPARAM(StatusShape.allCases.firstIndex(of: .circle) ?? 0), 0)
        }
        SendMessageW(item(.statusReset), UINT(CB_SETCURSEL), 0, 0)
        check(item(.includesActive), false)
    }

    /// layoutRows are the installed layouts, plus a saved one Windows no longer has, so the list still shows the choice.
    private var layoutRows: [InputLayoutLock.Layout] {
        guard let saved = original.keyMapping.terminalInputSource, !layouts.contains(where: { $0.id == saved }) else { return layouts }
        return layouts + [InputLayoutLock.Layout(id: saved, name: "\(saved) (unavailable)")]
    }

    /// keyMapping reads the Key Mapping tab's layout lock and folder.
    private var keyMapping: KeyMappingSettings {
        var settings = original.keyMapping
        let layoutRow = row(.inputLayout)
        settings.terminalInputSource = layoutRows.indices.contains(layoutRow - 1) ? layoutRows[layoutRow - 1].id : nil
        settings.configDirectory = configDirectory
        return settings
    }

    /// showKeymap writes the keymap's folder and problems, and offers Use Default only for a folder of the user's. A folder
    /// not yet saved has no problems to show: its keymap is read on Save.
    private func showKeymap() {
        SetWindowTextW(item(.configDirectory), Array(configPath.utf16) + [0])
        EnableWindow(item(.defaultConfig), configDirectory == nil ? false : true)
        let diagnostics = Keys.keymap.diagnostics.map(KeyMappingSettings.diagnosticLine)
        let problems = configDirectory != original.keyMapping.configDirectory ? Self.readOnSave
            : diagnostics.isEmpty ? "No issues." : diagnostics.joined(separator: "\r\n")
        SetWindowTextW(item(.keymapDiagnostics), Array(problems.utf16) + [0])
        let hooks = NativeApp.hooks.diagnostics.map(KeyMappingSettings.diagnosticLine)
        SetWindowTextW(item(.hooksDiagnostics), Array((hooks.isEmpty ? "No issues." : hooks.joined(separator: "\r\n")).utf16) + [0])
    }

    static let readOnSave = "The keymap in this folder is read on Save."

    /// configPath is the chosen folder as Windows writes paths.
    private var configPath: String {
        var chosen = original.keyMapping
        chosen.configDirectory = configDirectory
        let folder = Keys.directory(chosen)
        return folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? folder.path
    }

    private func useConfig(_ directory: String?) {
        configDirectory = directory
        showKeymap()
    }

    /// blockedSoundName is the picked row's sound; row 0 is None.
    private var blockedSoundName: String? {
        let soundRow = row(.blockedSound)
        return soundRow > 0 && soundRow <= StatusSound.names.count ? StatusSound.names[soundRow - 1].name : nil
    }

    fileprivate func command(_ id: Int32, notification: Int32) {
        switch id {
        case Int32(IDOK): close(keeping: values)
        case Int32(IDCANCEL): close(keeping: nil)
        case Control.installSkill.rawValue where notification == BN_CLICKED:
            let outcome = installAgentSkill()
            nt_message_box(UnsafeMutableRawPointer(window), Array(outcome.text.utf16) + [0], Array(outcome.title.utf16) + [0],
                           UINT(MB_OK) | UINT(outcome.warning ? MB_ICONWARNING : MB_ICONINFORMATION))
        case Control.activeColor.rawValue where notification == BN_CLICKED: pickColor(.active)
        case Control.blockedColor.rawValue where notification == BN_CLICKED: pickColor(.blocked)
        case Control.completedColor.rawValue where notification == BN_CLICKED: pickColor(.completed)
        case Control.resetStatus.rawValue where notification == BN_CLICKED: resetAgentStatus()
        case Control.chooseConfig.rawValue where notification == BN_CLICKED:
            var path = [UInt16](repeating: 0, count: 32768)
            if nt_pick_folder(UnsafeMutableRawPointer(window), Array("Choose the folder holding keymap.conf".utf16) + [0],
                              Array(configPath.utf16) + [0], &path, Int32(path.count)) == 1 {
                useConfig(String(decoding: path.prefix { $0 != 0 }, as: UTF16.self))
            }
        case Control.defaultConfig.rawValue where notification == BN_CLICKED: useConfig(nil)
        case Control.reloadKeymap.rawValue where notification == BN_CLICKED:
            Keys.reload(owner: window, quiet: true)
            showKeymap()
        case Control.reloadHooks.rawValue where notification == BN_CLICKED:
            NativeApp.hooks.reload()
            showKeymap()
        case Control.blockedSound.rawValue where notification == CBN_SELCHANGE:
            if !loading, let name = blockedSoundName { StatusSoundPlayer.shared.preview(name) }
        case Control.banners.rawValue where notification == BN_CLICKED:
            EnableWindow(item(.sound), checked(.banners) ? true : false)
        case Control.directory.rawValue where notification == CBN_SELCHANGE:
            let custom = Self.directories.indices.contains(row(.directory)) && Self.directories[row(.directory)].0 == .custom
            EnableWindow(item(.customDirectory), custom ? true : false)
            EnableWindow(item(.chooseDirectory), custom ? true : false)
        case Control.chooseDirectory.rawValue where notification == BN_CLICKED:
            var path = [UInt16](repeating: 0, count: 32768)
            if nt_pick_folder(UnsafeMutableRawPointer(window), Array("Choose a directory for new sessions".utf16) + [0],
                              Array(text(.customDirectory).utf16) + [0], &path, Int32(path.count)) == 1 {
                SetWindowTextW(item(.customDirectory), path)
            }
        case Control.follows.rawValue where notification == BN_CLICKED:
            EnableWindow(item(.darkTheme), checked(.follows) ? true : false)
            changed()
        case Control.theme.rawValue where notification == LBN_SELCHANGE, Control.darkTheme.rawValue where notification == LBN_SELCHANGE,
             Control.fontFamily.rawValue where notification == CBN_SELCHANGE, Control.size.rawValue where notification == EN_CHANGE,
             Control.sidebarFontSize.rawValue where notification == EN_CHANGE, Control.interfaceFontSize.rawValue where notification == EN_CHANGE:
            changed()
        default: break
        }
    }

    private func changed() {
        guard !loading else { return }
        preview(values)
    }

    /// close keeps `kept`, or puts the opening values back for nil.
    fileprivate func close(keeping kept: Values?) {
        guard let window else { return }
        if kept == nil { preview(original) }
        finish(kept)
        self.window = nil
        DestroyWindow(window)
        if let font { DeleteObject(font) }
        Self.current = nil
    }
}

private let settingsWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        switch message {
        case UINT(WM_COMMAND):
            SettingsWindow.current?.command(Int32(wParam & 0xFFFF), notification: Int32(wParam >> 16 & 0xFFFF))
            return 0
        case UINT(WM_NOTIFY):
            if let header = UnsafePointer<NMHDR>(bitPattern: Int(lParam)), header.pointee.code == SettingsWindow.tabChanged {
                SettingsWindow.current?.showPage()
            }
            return 0
        case UINT(WM_DPICHANGED):
            if let suggested = UnsafePointer<RECT>(bitPattern: UInt(lParam)) {
                SettingsWindow.current?.dpiChanged(UInt32(wParam >> 16 & 0xFFFF), suggested: suggested.pointee)
            }
            return 0
        case UINT(WM_CLOSE):
            SettingsWindow.current?.close(keeping: nil)
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}
