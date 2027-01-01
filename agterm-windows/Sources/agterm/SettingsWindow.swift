import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// SettingsWindow is agterm-win's Settings, a drawn card with macOS agterm's sections: General, Appearance, Interface,
/// Notifications, Agent Status, Key Mapping and Phones, each in its own SettingsWindow+<Section>.swift. An appearance change
/// previews on the terminals at once; Save keeps every change, and Cancel, Esc and the close box put back what was there
/// when the window opened, as the macOS theme picker previews, commits and cancels. Reload and Install act at once.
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
        /// phoneIdleMinutes is Settings ▸ Phones' inactivity timer, nil for Off.
        var phoneIdleMinutes: Int?
        /// pairingSshd is Settings ▸ Phones' Non-standard ssh server, nil for the system sshd.
        var pairingSshd: PairingSshd?
        /// phonesUseTheme is Settings ▸ Phones' Use this terminal's theme on phones.
        var phonesUseTheme = false
        /// liveUnavailable is why this launch could not use Live sessions; shown, never edited.
        var liveUnavailable: String?
        /// unreadableSettings names a settings file that could not be read; the restore mode then starts unpicked (#832).
        var unreadableSettings: String?
        /// restorePicked is whether a restore mode is chosen, which an unreadable settings file needs before any save.
        var restorePicked = true
        /// sshLinks is Settings ▸ SSH's Open ssh:// links in agterm: whether agterm is registered for the scheme (#909).
        var sshLinks = false
        /// wslDistributions are the WSL distributions Run ssh in lists; shown, never edited.
        var wslDistributions: [String] = []
        /// sshRemotes are the remotes.conf names Run ssh in lists; shown, never edited.
        var sshRemotes: [String] = []
        /// defaultTerminal is Settings ▸ System's Open console programs in agterm: agterm as Windows' default terminal (#908).
        var defaultTerminal = false
    }

    /// Face is a control's font: body text, a section's heading, or a caption over a group of rows.
    typealias Face = DialogFace

    private(set) static var current: SettingsWindow?

    let original: Values
    let themes: [String]
    let fonts: [String]
    let distributions: [String]
    let layouts: [InputLayoutLock.Layout]
    /// configDirectory is the Key Mapping folder Save keeps, nil for the default.
    var configDirectory: String?
    private let preview: (Values) -> Void
    private let finish: (Values?) -> Void
    private(set) var window: HWND?
    /// owner is the agterm window Settings opened over, nil when it opened over none.
    private(set) var owner: HWND?
    private var tabs: HWND?
    private var pages: [[HWND?]] = SettingsTab.allCases.map { _ in [] }
    private var faces: [Face: HFONT] = [:]
    private var dpi: Int32 = 96
    /// building is the section whose controls add() is making, -1 for the ones every section shares.
    private var building = -1
    /// placed are the controls, their rectangles in 96-DPI units and their font, to lay out again when the DPI changes.
    private var placed: [(control: HWND, frame: RECT, face: Face)] = []
    var loading = true
    /// statusColors are the Agent Status section's picked colors as 0xRRGGBB, nil for a state's default.
    var statusColors: [AgentStatus: UInt32] = [:]
    /// phones is the Phones section's model, made when the section is built.
    var phones: PhonesModel?
    /// sshdProblem is why phones would list no sessions on this PC, read when the Phones tab is built.
    var sshdProblem: SshdShell.Problem?

    // UDM_SETBUDDY, UDM_SETRANGE32, UDM_SETPOS32, UDM_GETPOS32; TCM_INSERTITEMW, TCM_GETCURSEL; TCN_SELCHANGE
    private static let setBuddy = UINT(WM_USER + 105), setRange = UINT(WM_USER + 111), setPosition = UINT(WM_USER + 113),
                       getPosition = UINT(WM_USER + 114)
    private static let insertTab = UINT(0x133E), currentTab = UINT(0x130B), selectTab = UINT(0x130C)  // TCM_SETCURSEL
    fileprivate static let tabChanged = UINT(bitPattern: -551)

    enum Control: Int32 {
        case theme = 101, follows, darkTheme, fontFamily, size, sizeArrows, banners, sound, unseenCount, flash
        case directory, customDirectory, placement, confirmClose, rightClickPastes, scrollLines, scrollArrows, restoreMode, flaggedLayout
        case installSkill, blockedSound, chooseDirectory, undoClose, attentionIndicator, clipboardWrite, sessionInfo, quickSize
        case activeColor, blockedColor, completedColor, activeShape, blockedShape, completedShape, statusReset, includesActive, resetStatus
        case inputLayout, configDirectory, chooseConfig, defaultConfig, keymapDiagnostics, reloadKeymap, inheritGhostty, linkOpenMode
        case confirmQuit, sidebarDensity, sidebarFontSize, sidebarFontArrows, interfaceFontSize, interfaceFontArrows
        case hooksDiagnostics, reloadHooks, alwaysDark, dialogStyle, serverUpdates, appIcon, inputLayoutMode
        case phonesSshd, openSshSettings, phonesList, addPhone, removePhone, phonesNote, phoneIdle
        case pairingEnabled, pairingProgram, choosePairingProgram, pairingConfig, choosePairingConfig, pairingPort, pairingProblem
        case phonesTheme, installHooks, copySshdFix, cursorStyle, cursorBlink, paneMute, paneMuteArrows, badgeReset
        case workspaceRowClick, activeWindowOnly, workspaceWeight, sidebarTint, snoozeWakeMode
        case acrossWindows, autoFollow, autoFollowAway, toolbarMode
        case sshLinks, sshLinkState, sshDefaultApps, sshRunIn, sshContainer, sshClientState, sshInstallClient, sshAgentOffers
        case sshAgentState, sshEnableAgent, sshInstallGuide, sshAgentGuide, defaultTerminal, defaultTerminalState, defaultTerminalSettings
        case webPages, webPagesClear, webPagesState, wslAgentTarget, language
    }

    static let tabStop = Int32(WS_TABSTOP)
    static let toggle = Int32(BS_AUTOCHECKBOX) | Int32(WS_TABSTOP)
    static let dropList = Int32(CBS_DROPDOWNLIST) | Int32(WS_VSCROLL) | Int32(WS_TABSTOP)
    static let push = DialogButton.push
    /// navigationWidth is the left column the sections are listed in, in points.
    private static let navigationWidth: Int32 = 144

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
        self.owner = owner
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
        var frame = RECT(left: 0, top: 0, right: scaled(520 + Self.navigationWidth), bottom: scaled(640))
        let style = DWORD(WS_OVERLAPPED) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU)
        AdjustWindowRectExForDpi(&frame, style, false, 0, UINT(dpi))
        var ownerFrame = RECT()
        if let owner { GetWindowRect(owner, &ownerFrame) }
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let x = owner == nil ? CW_USEDEFAULT : ownerFrame.left + (ownerFrame.right - ownerFrame.left - width) / 2
        let y = owner == nil ? CW_USEDEFAULT : ownerFrame.top + (ownerFrame.bottom - ownerFrame.top - height) / 2
        guard let window = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME) | DWORD(WS_EX_CONTROLPARENT), className,
                                           Array(L10n.t("settings.title").utf16) + [0], style, x, y, width, height, owner, nil, instance, nil) else {
            log(.error, "settings: CreateWindowExW failed: \(GetLastError())")
            Self.current = nil
            return
        }
        self.window = window
        nt_window_icons(UnsafeMutableRawPointer(window))
        makeFonts()

        let skinned = nt_skin_controls_begin()
        // the tab control is NativeSkin's navigation list; TCS_MULTILINE keeps it from adding scroll arrows of its own
        tabs = add("SysTabControl32", "", Int32(WS_CLIPSIBLINGS) | Int32(TCS_MULTILINE) | Self.tabStop, 0, 0, Self.navigationWidth + 4, 640)
        for (index, tab) in SettingsTab.allCases.enumerated() { addTab(tab.title, at: index) }
        for (index, tab) in SettingsTab.allCases.enumerated() {
            building = index
            add("STATIC", tab.title, Int32(SS_NOPREFIX), 28, 8, 464, 32, face: .heading)
            switch tab {
            case .general: addGeneral()
            case .appearance: addAppearance()
            case .interface: addInterface()
            case .language: addLanguage()
            case .notifications: addNotifications()
            case .agentStatus: addAgentStatus()
            case .keyMapping: addKeyMapping()
            case .phones: addPhones()
            case .ssh: addSsh()
            case .system: addSystem()
            }
        }
        building = -1
        add("BUTTON", L10n.t("common.save"), Int32(BS_DEFPUSHBUTTON) | Self.tabStop, 316, 600, 92, 28, id: Int32(IDOK))
        add("BUTTON", L10n.t("common.cancel"), Self.push, 416, 600, 92, 28, id: Int32(IDCANCEL))
        nt_skin_controls_end(skinned)

        showKeymap()
        applyChrome()
        loading = false
        ShowWindow(window, SW_SHOW)
        SetFocus(tabs)
    }

    /// add makes a child at 96-DPI `x`, `y` in the section being built, right of the navigation column.
    @discardableResult
    func add(_ className: String, _ text: String, _ style: Int32, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32,
             id: Int32 = 0, exStyle: Int32 = 0, face: Face = .body) -> HWND? {
        let visible = building <= 0 ? DWORD(WS_VISIBLE) : 0
        let left = className == "SysTabControl32" ? x : x + Self.navigationWidth
        let child = CreateWindowExW(DWORD(exStyle), Array(className.utf16) + [0], Array(text.utf16) + [0],
                                    DWORD(WS_CHILD) | visible | DWORD(bitPattern: style),
                                    MulDiv(left, dpi, 96), MulDiv(y, dpi, 96), MulDiv(width, dpi, 96), MulDiv(height, dpi, 96),
                                    window, HMENU(bitPattern: Int(id)), GetModuleHandleW(nil), nil)
        SendMessageW(child, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: faces[face]))), 1)
        if let child, width > 0 { placed.append((child, RECT(left: left, top: y, right: left + width, bottom: y + height), face)) }
        if building >= 0 { pages[building].append(child) }
        return child
    }

    /// addCaption heads a group of rows.
    func addCaption(_ text: String, _ x: Int32, _ y: Int32, _ width: Int32) {
        add("STATIC", text, Int32(SS_NOPREFIX), x, y, width, 20, face: .caption)
    }

    /// addSpin is a number field and its arrows, drawn beside it, between `range`'s bounds; the arrows hold the value.
    func addSpin(_ edit: Control, _ arrows: Control, _ x: Int32, _ y: Int32, width: Int32, range: ClosedRange<Int>, value: Int) {
        let field = add("EDIT", "", Int32(ES_NUMBER) | Self.tabStop, x, y, width, 24, id: edit.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        // UDS_HORZ: the left arrow lowers, the right one raises; with no UDS_ALIGN* the arrows keep their own place
        let spin = add("msctls_updown32", "", Int32(UDS_SETBUDDYINT) | Int32(UDS_ARROWKEYS) | Int32(UDS_HORZ), x + width + 4, y, 56, 24,
                       id: arrows.rawValue)
        SendMessageW(spin, Self.setBuddy, WPARAM(UInt(bitPattern: Int(bitPattern: field))), 0)
        SendMessageW(spin, Self.setRange, WPARAM(range.lowerBound), LPARAM(range.upperBound))
        SendMessageW(spin, Self.setPosition, 0, LPARAM(value))
    }

    /// spinValue is the value `arrows` hold.
    func spinValue(_ arrows: Control) -> Int { Int(Int32(truncatingIfNeeded: SendMessageW(item(arrows), Self.getPosition, 0, 0))) }

    private func makeFonts() {
        func font(points: Int32, weight: Int32) -> HFONT? {
            CreateFontW(-MulDiv(points, dpi, 72), 0, 0, 0, weight, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY), DWORD(DEFAULT_PITCH), Array("Segoe UI".utf16) + [0])
        }
        faces = [:]
        for (face, points, weight) in [(Face.body, Int32(9), FW_NORMAL), (.heading, 15, FW_SEMIBOLD), (.caption, 10, FW_SEMIBOLD)] {
            faces[face] = font(points: points, weight: weight)
        }
    }

    private func releaseFonts(_ old: [Face: HFONT]) {
        for font in old.values { DeleteObject(font) }
    }

    /// dpiChanged lays the window out again at `newDPI`, after a move to a monitor with another scale.
    fileprivate func dpiChanged(_ newDPI: UInt32, suggested: RECT) {
        guard let window else { return }
        dpi = Int32(newDPI)
        let previous = faces
        makeFonts()
        SetWindowPos(window, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        nt_window_icons(UnsafeMutableRawPointer(window))
        for (control, frame, face) in placed {
            SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: faces[face]))), 0)
            MoveWindow(control, MulDiv(frame.left, dpi, 96), MulDiv(frame.top, dpi, 96), MulDiv(frame.right - frame.left, dpi, 96),
                       MulDiv(frame.bottom - frame.top, dpi, 96), true)
        }
        releaseFonts(previous)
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

    /// showPage shows the selected section's controls and hides the others'.
    fileprivate func showPage() {
        let selected = Int(SendMessageW(tabs, Self.currentTab, 0, 0))
        for (index, controls) in pages.enumerated() {
            for control in controls { ShowWindow(control, index == selected ? SW_SHOW : SW_HIDE) }
        }
        // a control a page shows only in some states is hidden again after it
        showSshContainer()
    }

    func addString(_ text: String, to control: HWND?, message: Int32) {
        let units = Array(text.utf16) + [0]
        units.withUnsafeBufferPointer { _ = SendMessageW(control, UINT(message), 0, LPARAM(Int(bitPattern: $0.baseAddress))) }
    }

    /// fill lists `rows` in a drop-down and picks `selected`'s row, the first when it is nil or out of range.
    func fill(_ combo: HWND?, _ rows: [String], selected: Int?) {
        rows.forEach { addString($0, to: combo, message: CB_ADDSTRING) }
        SendMessageW(combo, UINT(CB_SETCURSEL), WPARAM(selected.flatMap { rows.indices.contains($0) ? $0 : nil } ?? 0), 0)
    }

    func check(_ control: HWND?, _ on: Bool) {
        SendMessageW(control, UINT(BM_SETCHECK), WPARAM(on ? BST_CHECKED : BST_UNCHECKED), 0)
    }

    func item(_ control: Control) -> HWND? { GetDlgItem(window, control.rawValue) }

    func checked(_ control: Control) -> Bool { checked(item(control)) }

    func checked(_ control: HWND?) -> Bool { SendMessageW(control, UINT(BM_GETCHECK), 0, 0) == LRESULT(BST_CHECKED) }

    func row(_ control: Control) -> Int {
        Int(SendMessageW(item(control), UINT(CB_GETCURSEL), 0, 0))
    }

    func text(_ control: Control) -> String {
        var units = [UInt16](repeating: 0, count: 1024)
        let count = GetWindowTextW(item(control), &units, Int32(units.count))
        return String(decoding: units.prefix(Int(count)), as: UTF16.self)
    }

    /// pickFolder asks for a folder starting at `start`; nil when the dialog is cancelled.
    func pickFolder(_ title: String, start: String) -> String? {
        var path = [UInt16](repeating: 0, count: 32768)
        guard nt_pick_folder(UnsafeMutableRawPointer(window), Array(title.utf16) + [0], Array(start.utf16) + [0], &path, Int32(path.count)) == 1
        else { return nil }
        return String(decoding: path.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// values reads every section's controls.
    private var values: Values {
        Values(appearance: appearance, points: points, notifications: notifications, general: general, interface: interface,
               agentStatus: agentStatus, keyMapping: keyMapping, blockedStatusSound: blockedSoundName, serverAtLaunch: serverAtLaunch,
               phoneIdleMinutes: phoneIdleMinutes, pairingSshd: pairingSshd, phonesUseTheme: phonesUseTheme,
               restorePicked: row(.restoreMode) >= 0, sshLinks: checked(.sshLinks), wslDistributions: original.wslDistributions,
               sshRemotes: original.sshRemotes, defaultTerminal: checked(.defaultTerminal))
    }

    fileprivate func command(_ id: Int32, notification: Int32) {
        switch id {
        case Int32(IDOK): close(keeping: values)
        case Int32(IDCANCEL): close(keeping: nil)
        default:
            if generalCommand(id, notification: notification) || appearanceCommand(id, notification: notification)
                || notificationsCommand(id, notification: notification) || agentStatusCommand(id, notification: notification)
                || phonesCommand(id, notification: notification) || systemCommand(id, notification: notification) {
                return
            }
            _ = keyMappingCommand(id, notification: notification)
        }
    }

    /// changed previews the appearance as the controls now have it.
    func changed() {
        guard !loading else { return }
        preview(values)
    }

    /// close keeps `kept`, or puts the opening values back for nil.
    fileprivate func close(keeping kept: Values?) {
        guard let window else { return }
        AddPhoneWindow.current?.close()
        phones?.changed = {}
        if kept == nil { preview(original) }
        finish(kept)
        self.window = nil
        DestroyWindow(window)
        releaseFonts(faces)
        faces = [:]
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
        case UINT(WM_ACTIVATE):
            if wParam & 0xFFFF != WPARAM(WA_INACTIVE) { SettingsWindow.current?.phonesActivated() }
            return DefWindowProcW(window, message, wParam, lParam)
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
