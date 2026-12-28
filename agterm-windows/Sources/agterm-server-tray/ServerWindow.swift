import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// ServerWindow is the icon's one window (#948), opened by a left click or Open agterm-server: the server's state with
/// Start, Stop and Restart, who is connected now, the paired phones with Pair and Remove, the sign-in switch and the log.
/// Closing it leaves the icon and the server. Standard controls in the chrome palette, as Settings and Add Phone are, so
/// Tab, the access keys and UI Automation work as they do there.
@MainActor
final class ServerWindow {
    private(set) static var current: ServerWindow?
    var handle: HWND? { window }

    enum Control: Int32 {
        case heading = 701, detail, start, restart, stop, note, connectedLabel, clients, phonesLabel, phones, pair, remove, phonesNote,
             signIn, log, close
    }

    private enum Face { case body, heading }

    private var window: HWND?
    private var dpi: Int32 = 96
    private var faces: [Face: HFONT] = [:]
    private var placed: [(control: HWND, frame: RECT, face: Face)] = []
    private let phones: PhonesModel
    private var shownClients: [String] = []
    private var shownPhones: [String] = []
    /// phonesRead is whether the first reading of the phones has ended: until then the list says it is reading, not "No phones".
    private var phonesRead = false
    private var shownHeading = ""
    /// noteText and phonesNoteText are the notes shown: each takes its rows only while it has text (reflow).
    private var noteText = "", phonesNoteText = ""

    private static let width: Int32 = 460, height: Int32 = 520
    private static let style = DWORD(WS_OVERLAPPED) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU) | DWORD(WS_MINIMIZEBOX)

    static func show(status: ServerTrayStatus, signIn: Bool, phones: @autoclosure () -> PhonesModel) {
        if let open = current, let window = open.window {
            ShowWindow(window, SW_RESTORE)
            SetForegroundWindow(window)
            return
        }
        let created = ServerWindow(phones: phones())
        current = created
        created.create(status: status, signIn: signIn)
    }

    private init(phones: PhonesModel) {
        self.phones = phones
    }

    private func create(status: ServerTrayStatus, signIn: Bool) {
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-server-window".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = serverWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)) // IDC_ARROW
            windowClass.hbrBackground = HBRUSH(bitPattern: Int(COLOR_BTNFACE + 1))
            windowClass.lpszClassName = name.baseAddress
            _ = RegisterClassExW(&windowClass)
        }
        dpi = Int32(GetDpiForSystem())
        var frame = RECT(left: 0, top: 0, right: scaled(Self.width), bottom: scaled(Self.height))
        let style = Self.style
        AdjustWindowRectExForDpi(&frame, style, false, 0, UINT(dpi))
        // near the notification area, as Windows' own flyouts open: the work area's lower right
        var work = RECT()
        SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &work, 0)
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        guard let window = CreateWindowExW(DWORD(WS_EX_CONTROLPARENT), className, Array("agterm-server".utf16) + [0], style,
                                           work.right - width - scaled(12), work.bottom - height - scaled(12), width, height,
                                           nil, nil, instance, nil) else {
            log(.error, "server window: CreateWindowExW failed: \(GetLastError())")
            Self.current = nil
            return
        }
        self.window = window
        nt_window_icons(UnsafeMutableRawPointer(window))
        makeFonts()

        // the skin draws the buttons' text itself, with no mnemonics (ServerTray.WindowLabel); Tab reaches every button
        let skinned = nt_skin_controls_begin()
        let text = Int32(SS_NOPREFIX)
        let list = Int32(LBS_NOTIFY) | Int32(LBS_NOINTEGRALHEIGHT) | Int32(WS_VSCROLL) | Int32(WS_TABSTOP) | Int32(WS_BORDER)
        add("STATIC", "", text, 20, 16, 250, 30, id: .heading, face: .heading)
        add("STATIC", "", text | Int32(SS_ENDELLIPSIS), 20, 48, 280, 20, id: .detail)
        add("BUTTON", ServerTray.WindowLabel.start.rawValue, DialogButton.push, 348, 20, 92, 28, id: .start)
        add("BUTTON", ServerTray.WindowLabel.restart.rawValue, DialogButton.push, 248, 20, 92, 28, id: .restart)
        add("BUTTON", ServerTray.WindowLabel.stop.rawValue, DialogButton.push, 348, 20, 92, 28, id: .stop)
        add("STATIC", "", text, 20, 74, 420, 36, id: .note)
        add("STATIC", "Connected now", text, 20, 116, 420, 20, id: .connectedLabel)
        add("LISTBOX", "", list, 20, 138, 420, 84, id: .clients)
        add("STATIC", "Phones", text, 20, 236, 420, 20, id: .phonesLabel)
        add("LISTBOX", "", list, 20, 258, 420, 84, id: .phones)
        add("BUTTON", ServerTray.WindowLabel.pair.rawValue, DialogButton.push, 20, 350, 120, 28, id: .pair)
        add("BUTTON", ServerTray.WindowLabel.remove.rawValue, DialogButton.push, 148, 350, 92, 28, id: .remove)
        add("STATIC", "", text, 20, 384, 420, 34, id: .phonesNote)
        add("BUTTON", ServerTray.WindowLabel.signIn.rawValue,
            Int32(BS_AUTOCHECKBOX) | Int32(WS_TABSTOP), 20, 428, 420, 22, id: .signIn)
        add("BUTTON", ServerTray.WindowLabel.openLog.rawValue, DialogButton.push, 20, 476, 110, 28, id: .log)
        add("BUTTON", ServerTray.WindowLabel.close.rawValue, DialogButton.push, 348, 476, 92, 28, id: .close)
        nt_skin_controls_end(skinned)
        nt_skin_window(UnsafeMutableRawPointer(window))

        // the state line is a live region: Narrator says "Stopped", "Running", "Failed to start" when it changes
        nt_access_live(UnsafeMutableRawPointer(item(.heading)), 0)
        SendMessageW(item(.signIn), UINT(BM_SETCHECK), WPARAM(signIn ? BST_CHECKED : BST_UNCHECKED), 0)
        update(status)
        phones.changed = { [weak self] in
            self?.phonesRead = true
            self?.showPhones()
        }
        showPhones()
        reflow()
        Task { @MainActor in await phones.refresh() }
        ShowWindow(window, SW_SHOW)
        SetForegroundWindow(window)
    }

    /// update shows `status`: the state, the buttons it allows and who is connected.
    func update(_ status: ServerTrayStatus) {
        guard window != nil else { return }
        let top = ServerTray.window(status)
        if top.heading != shownHeading {
            shownHeading = top.heading
            setText(.heading, top.heading)
            nt_access_live_changed(UnsafeMutableRawPointer(item(.heading)))
        }
        setText(.detail, top.detail)
        if (top.note ?? "") != noteText {
            noteText = top.note ?? ""
            setText(.note, noteText)
            reflow()
        }
        var running = false, startable = false
        switch status.state {
        case .running: running = true
        case .stopped, .failed: startable = true
        case .starting, .stopping, .agtermServes: break
        }
        ShowWindow(item(.start), running ? SW_HIDE : SW_SHOW)
        EnableWindow(item(.start), startable)
        ShowWindow(item(.restart), running ? SW_SHOW : SW_HIDE)
        ShowWindow(item(.stop), running ? SW_SHOW : SW_HIDE)

        var lines: [String] = []
        if case .running(_, let clients) = status.state { lines = clients.map { ServerTray.clientLine($0) } }
        if lines.isEmpty { lines = [running ? "Nobody is connected" : "Nobody can connect while the server is stopped"] }
        guard lines != shownClients else { return }
        shownClients = lines
        fill(.clients, lines)
        EnableWindow(item(.clients), running && status.connected > 0)
    }

    private func showPhones() {
        guard window != nil else { return }
        var lines = phones.phones.map { "\($0.name) · added \(PhonesModel.pairedText($0.paired))" }
        if lines.isEmpty { lines = [phonesRead ? "No phones" : "Reading the phones…"] }
        if lines != shownPhones {
            shownPhones = lines
            fill(.phones, lines)
        }
        EnableWindow(item(.phones), !phones.phones.isEmpty)
        nameRemove()
        if (phones.note ?? "") != phonesNoteText {
            phonesNoteText = phones.note ?? ""
            setText(.phonesNote, phonesNoteText)
            reflow()
        }
    }

    /// nameRemove enables Remove for a picked phone, and names it for UI Automation: "Remove Mira's phone".
    private func nameRemove() {
        let phone = selectedPhone
        EnableWindow(item(.remove), phone != nil)
        let name = Array((phone.map { "Remove \($0.name)" } ?? "").utf16) + [0]
        nt_access_name(UnsafeMutableRawPointer(item(.remove)), name)
    }

    /// showSignIn checks the switch as the logon start is, and greys it while `agterm-server autostart` runs.
    func showSignIn(_ on: Bool, busy: Bool = false) {
        guard window != nil else { return }
        SendMessageW(item(.signIn), UINT(BM_SETCHECK), WPARAM(on ? BST_CHECKED : BST_UNCHECKED), 0)
        EnableWindow(item(.signIn), !busy)
    }

    /// restyle colors the window again after Windows' app mode changed.
    func restyle() {
        guard let window else { return }
        nt_skin_window(UnsafeMutableRawPointer(window))
        RedrawWindow(window, nil, nil, UINT(RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN))
    }

    private var selectedPhone: AuthorizedPhone? {
        let row = Int(SendMessageW(item(.phones), UINT(LB_GETCURSEL), 0, 0))
        return phones.phones.indices.contains(row) ? phones.phones[row] : nil
    }

    private func fill(_ control: Control, _ lines: [String]) {
        let list = item(control)
        SendMessageW(list, UINT(LB_RESETCONTENT), 0, 0)
        for line in lines {
            let units = Array(line.utf16) + [0]
            units.withUnsafeBufferPointer { _ = SendMessageW(list, UINT(LB_ADDSTRING), 0, LPARAM(Int(bitPattern: $0.baseAddress))) }
        }
    }

    fileprivate func command(_ id: Int32, notification: Int32) {
        switch Control(rawValue: id) {
        case .start: TrayApp.shared.windowAsked(.start)
        case .restart: TrayApp.shared.windowAsked(.restart)
        case .stop: TrayApp.shared.windowAsked(.stop)
        case .pair: TrayApp.shared.windowAsked(.pair)
        case .log: TrayApp.shared.windowAsked(.openLog)
        case .signIn: TrayApp.shared.windowAsked(.signIn)
        case .phones where notification == LBN_SELCHANGE: nameRemove()
        case .remove: removeSelected()
        case .close: close()
        default:
            if id == Int32(IDCANCEL) { close() }
        }
    }

    private func removeSelected() {
        guard let phone = selectedPhone, let window else { return }
        let text = "Remove \(phone.name)?\n\nIt can no longer sign in to this PC. A connection it has open ends when the phone closes it."
        guard MessageBoxW(window, Array(text.utf16) + [0], Array("agterm-server".utf16) + [0],
                          UINT(MB_OKCANCEL | MB_ICONQUESTION | MB_DEFBUTTON2)) == IDOK else { return }
        Task { @MainActor in await phones.remove(phone) }
    }

    /// refreshPhones reads the phones again, after Pair a phone added one.
    func refreshPhones() {
        Task { @MainActor in await phones.refresh() }
    }

    private func scaled(_ value: Int32) -> Int32 { MulDiv(value, dpi, 96) }

    /// reflow stacks the rows under the state line, gives a note its rows only while it has text, and fits the window's
    /// height to them, keeping its bottom edge: no empty band under the state line or above the switch.
    private func reflow() {
        guard let window else { return }
        var y: Int32 = 76
        func row(_ control: Control, _ height: Int32, gap: Int32) {
            place(control, top: y, height: height)
            y += height + gap
        }
        ShowWindow(item(.note), noteText.isEmpty ? SW_HIDE : SW_SHOW)
        if !noteText.isEmpty { row(.note, 36, gap: 6) }
        row(.connectedLabel, 20, gap: 2)
        row(.clients, 84, gap: 14)
        row(.phonesLabel, 20, gap: 2)
        row(.phones, 84, gap: 8)
        place(.remove, top: y, height: 28)
        row(.pair, 28, gap: 10)
        ShowWindow(item(.phonesNote), phonesNoteText.isEmpty ? SW_HIDE : SW_SHOW)
        if !phonesNoteText.isEmpty { row(.phonesNote, 34, gap: 8) }
        row(.signIn, 22, gap: 16)
        place(.close, top: y, height: 28)
        row(.log, 28, gap: 16)

        var frame = RECT(left: 0, top: 0, right: scaled(Self.width), bottom: scaled(y))
        AdjustWindowRectExForDpi(&frame, Self.style, false, 0, UINT(dpi))
        var now = RECT()
        GetWindowRect(window, &now)
        let height = frame.bottom - frame.top
        SetWindowPos(window, nil, now.left, now.bottom - height, now.right - now.left, height,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS))
        // the moved controls and the fields the skin draws around them leave their old places painted otherwise
        RedrawWindow(window, nil, nil, UINT(RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN))
    }

    private func place(_ control: Control, top: Int32, height: Int32) {
        guard let child = item(control), let index = placed.firstIndex(where: { $0.control == child }) else { return }
        placed[index].frame.top = top
        placed[index].frame.bottom = top + height
        let frame = placed[index].frame
        MoveWindow(child, scaled(frame.left), scaled(frame.top), scaled(frame.right - frame.left), height == 0 ? 0 : scaled(height), true)
    }

    @discardableResult
    private func add(_ className: String, _ text: String, _ style: Int32, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32,
                     id: Control, face: Face = .body) -> HWND? {
        let child = CreateWindowExW(0, Array(className.utf16) + [0], Array(text.utf16) + [0],
                                    DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(bitPattern: style),
                                    scaled(x), scaled(y), scaled(width), scaled(height),
                                    window, HMENU(bitPattern: Int(id.rawValue)), GetModuleHandleW(nil), nil)
        SendMessageW(child, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: faces[face]))), 1)
        if let child { placed.append((child, RECT(left: x, top: y, right: x + width, bottom: y + height), face)) }
        return child
    }

    private func item(_ control: Control) -> HWND? { GetDlgItem(window, control.rawValue) }

    private func setText(_ control: Control, _ text: String) {
        SetWindowTextW(item(control), Array(text.utf16) + [0])
    }

    private func makeFonts() {
        func font(points: Int32, weight: Int32) -> HFONT? {
            CreateFontW(-MulDiv(points, dpi, 72), 0, 0, 0, weight, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY), DWORD(DEFAULT_PITCH), Array("Segoe UI".utf16) + [0])
        }
        let made: [Face: HFONT?] = [.body: font(points: 9, weight: FW_NORMAL), .heading: font(points: 14, weight: FW_SEMIBOLD)]
        faces = made.compactMapValues { $0 }
    }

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
            MoveWindow(control, scaled(frame.left), scaled(frame.top), scaled(frame.right - frame.left), scaled(frame.bottom - frame.top), true)
        }
        for font in previous.values { DeleteObject(font) }
        reflow()
        InvalidateRect(window, nil, true)
    }

    func close() {
        guard let window else { return }
        self.window = nil
        phones.changed = {}
        DestroyWindow(window)
        for font in faces.values { DeleteObject(font) }
        faces = [:]
        Self.current = nil
    }
}

private let serverWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        switch message {
        case UINT(WM_COMMAND):
            ServerWindow.current?.command(Int32(wParam & 0xFFFF), notification: Int32(wParam >> 16 & 0xFFFF))
            return 0
        case UINT(WM_DPICHANGED):
            if let suggested = UnsafePointer<RECT>(bitPattern: UInt(lParam)) {
                ServerWindow.current?.dpiChanged(UInt32(wParam >> 16 & 0xFFFF), suggested: suggested.pointee)
            }
            return 0
        case UINT(WM_CLOSE):
            ServerWindow.current?.close()
            return 0
        case UINT(WM_SETTINGCHANGE):
            // the window hears a theme change too, so it never waits on the icon's hidden window to restyle it
            if let name = UnsafePointer<WCHAR>(bitPattern: UInt(lParam)), String(decodingCString: name, as: UTF16.self) == "ImmersiveColorSet" {
                TrayApp.shared.themeChanged()
            }
            return DefWindowProcW(window, message, wParam, lParam)
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}
