import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// AddPhoneWindow is the Add Phone dialog, macOS agterm's sheet as a window its owner waits on: a one-scan pairing code as
/// soon as it opens, the address it dials, and the phone's name once the phone has used it. Closing it before then
/// removes the code's login. Settings ▸ Phones and Pair Phone with This PC… pair this PC with it, and the same command in a server window that host,
/// which confirms each phone here before it adds one.
/// It lives in AgtermWinUI so agterm-server's tray icon opens the same dialog (#948).
@MainActor
public final class AddPhoneWindow {
    public private(set) static var current: AddPhoneWindow?
    /// log is where the dialog reports a failure; the program that shows it sets its own.
    public static var log: (LogLevel, String) -> Void = { _, _ in }
    /// handle is the window the message loop gives Tab, Enter and Esc to, as in a dialog.
    public var handle: HWND? { window }

    private enum Control: Int32 {
        case prompt = 601, address, endpoint, status, caution, renew, copy, cancel, added, check, connects, decline, confirm, update, stale
    }

    private let model: any PhonePairingFlow
    private let owner: HWND?
    private var window: HWND?
    private var dpi: Int32 = 96
    private var faces: [DialogFace: HFONT] = [:]
    /// icon draws the faint QR mark in the square once a code can no longer be used, as the Mac does.
    private var icon: HFONT?
    private var placed: [(control: HWND, frame: RECT, face: DialogFace)] = []
    private var addresses: [String] = []
    /// committed is the address the code on screen was asked for, picked or typed; nil before the first code.
    private var committed: String?
    private var showing: Task<Void, Never>?
    private var qr: [[Bool]]?
    /// stale is whether the address box holds other text than the code on screen was asked for, which hides the code.
    private var stale = false

    /// qrFrame is where the code is drawn, in 96-DPI units.
    private static let qrFrame = RECT(left: 100, top: 84, right: 320, bottom: 304)
    private static let width: Int32 = 420, height: Int32 = 500
    private static let timer = UINT_PTR(1)

    /// show opens the dialog for `flow`, made only when no dialog is open: one already open comes forward instead.
    public static func show(owner: HWND?, flow: @autoclosure () -> any PhonePairingFlow) {
        if let open = current, let window = open.window {
            SetForegroundWindow(window)
            return
        }
        let dialog = AddPhoneWindow(owner: owner, flow: flow())
        current = dialog
        dialog.create()
    }

    private init(owner: HWND?, flow: any PhonePairingFlow) {
        self.owner = owner
        model = flow
    }

    private func create() {
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-add-phone".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = addPhoneWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)) // IDC_ARROW
            windowClass.hbrBackground = HBRUSH(bitPattern: Int(COLOR_BTNFACE + 1))
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        dpi = Int32(owner.map { GetDpiForWindow($0) } ?? GetDpiForSystem())
        var frame = RECT(left: 0, top: 0, right: scaled(Self.width), bottom: scaled(Self.height))
        let style = DWORD(WS_OVERLAPPED) | DWORD(WS_CAPTION) | DWORD(WS_SYSMENU)
        AdjustWindowRectExForDpi(&frame, style, false, 0, UINT(dpi))
        var ownerFrame = RECT()
        if let owner { GetWindowRect(owner, &ownerFrame) }
        let width = frame.right - frame.left, height = frame.bottom - frame.top
        let x = owner == nil ? CW_USEDEFAULT : ownerFrame.left + (ownerFrame.right - ownerFrame.left - width) / 2
        let y = owner == nil ? CW_USEDEFAULT : ownerFrame.top + (ownerFrame.bottom - ownerFrame.top - height) / 2
        guard let window = CreateWindowExW(DWORD(WS_EX_DLGMODALFRAME) | DWORD(WS_EX_CONTROLPARENT), className,
                                           Array(L10n.t("phone.addButton").utf16) + [0], style, x, y, width, height, owner, nil, instance, nil) else {
            Self.log(.error, "add phone: CreateWindowExW failed: \(GetLastError())")
            Self.current = nil
            return
        }
        self.window = window
        nt_window_icons(UnsafeMutableRawPointer(window))
        makeFonts()

        let skinned = nt_skin_controls_begin()
        let centered = Int32(SS_CENTER) | Int32(SS_NOPREFIX)
        add("STATIC", L10n.t("phone.window.prompt"), centered, 20, 20, 380, 40, id: .prompt)
        add("STATIC", "\u{2714}", centered, 20, 150, 380, 40, id: .check, face: .heading)
        add("STATIC", "", centered, 20, 196, 380, 60, id: .added)
        add("STATIC", L10n.t("phone.window.connects"), Int32(SS_NOPREFIX), 40, 322, 80, 20, id: .connects)
        // editable: the phone may dial a name, address or port this PC cannot detect (a VPN, a forwarded port)
        let address = add("COMBOBOX", "", Self.editableList, 122, 318, 150, 200, id: .address)
        add("STATIC", "", Int32(SS_NOPREFIX), 280, 322, 130, 20, id: .endpoint)
        add("STATIC", "", centered, 20, 354, 380, 20, id: .status)
        add("STATIC", "", centered, 20, 376, 380, 36, id: .caution, face: .caption)
        add("STATIC", L10n.t("phone.staleQR"), centered, 110, 170, 200, 48, id: .stale)
        add("BUTTON", L10n.t("phone.window.showNewCode"), DialogButton.push, 150, 414, 120, 28, id: .renew)
        add("BUTTON", L10n.t("phone.copyCode"), DialogButton.push, 100, 458, 100, 28, id: .copy)
        add("BUTTON", L10n.t("phone.updateQR"), DialogButton.push, 208, 458, 100, 28, id: .update)
        add("BUTTON", L10n.t("common.cancel"), DialogButton.push, 316, 458, 92, 28, id: .cancel)
        add("BUTTON", L10n.t("phone.decline"), DialogButton.push, 208, 458, 100, 28, id: .decline)
        add("BUTTON", L10n.t("phone.addButton"), DialogButton.push, 316, 458, 92, 28, id: .confirm)
        nt_skin_controls_end(skinned)
        nt_skin_window(UnsafeMutableRawPointer(window))
        if let address { setEditMargins(address) }

        if let owner { EnableWindow(owner, false) }
        model.changed = { [weak self] in self?.render() }
        render()
        ShowWindow(window, SW_SHOW)
        SetTimer(window, Self.timer, 1000, nil)
        Task { @MainActor in
            await model.prepare()
            guard self.window != nil else { return }
            showCode(address: "")
        }
    }

    private func scaled(_ value: Int32) -> Int32 { MulDiv(value, dpi, 96) }

    private static let editableList = Int32(CBS_DROPDOWN) | Int32(CBS_AUTOHSCROLL) | Int32(WS_VSCROLL) | Int32(WS_TABSTOP)

    /// setEditMargins insets the editable combo's text as the drawn drop-down lists inset theirs, at the window's DPI.
    private func setEditMargins(_ combo: HWND) {
        guard let edit = FindWindowExW(combo, nil, Array("Edit".utf16) + [0], nil) else { return }
        SendMessageW(edit, UINT(EM_SETMARGINS), WPARAM(EC_LEFTMARGIN), LPARAM(scaled(6)))
    }

    private var typedAddress: String {
        var text = [WCHAR](repeating: 0, count: 256)
        GetWindowTextW(item(.address), &text, Int32(text.count))
        return String(decodingCString: text, as: UTF16.self).trimmingCharacters(in: .whitespaces)
    }

    /// update asks for a new code for `text`, empty for the flow's default address.
    private func update(_ text: String) {
        committed = text.isEmpty ? nil : text
        showCode(address: text)
    }

    /// restale hides the code, and disables Copy Code, while the address box holds other text than it was asked for.
    private func restale() {
        guard let window else { return }
        let now = qr != nil && committed != nil && typedAddress != committed
        guard now != stale else { return }
        stale = now
        EnableWindow(item(.copy), qr != nil && !stale)
        ShowWindow(item(.stale), stale ? SW_SHOW : SW_HIDE)
        var area = qrPixels
        InvalidateRect(window, &area, true)
    }

    @discardableResult
    private func add(_ className: String, _ text: String, _ style: Int32, _ x: Int32, _ y: Int32, _ width: Int32, _ height: Int32,
                     id: Control? = nil, face: DialogFace = .body) -> HWND? {
        let child = CreateWindowExW(0, Array(className.utf16) + [0], Array(text.utf16) + [0],
                                    DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(bitPattern: style),
                                    scaled(x), scaled(y), scaled(width), scaled(height),
                                    window, HMENU(bitPattern: Int(id?.rawValue ?? 0)), GetModuleHandleW(nil), nil)
        SendMessageW(child, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: faces[face]))), 1)
        if let child { placed.append((child, RECT(left: x, top: y, right: x + width, bottom: y + height), face)) }
        return child
    }

    private func item(_ control: Control) -> HWND? { GetDlgItem(window, control.rawValue) }

    private func addString(_ text: String, to control: HWND?, message: Int32) {
        let units = Array(text.utf16) + [0]
        units.withUnsafeBufferPointer { _ = SendMessageW(control, UINT(message), 0, LPARAM(Int(bitPattern: $0.baseAddress))) }
    }

    private func setText(_ control: Control, _ text: String) {
        SetWindowTextW(item(control), Array(text.utf16) + [0])
    }

    private func makeFonts() {
        func font(points: Int32, weight: Int32) -> HFONT? {
            CreateFontW(-MulDiv(points, dpi, 72), 0, 0, 0, weight, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                        DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY), DWORD(DEFAULT_PITCH), Array("Segoe UI".utf16) + [0])
        }
        let made: [DialogFace: HFONT?] = [.body: font(points: 9, weight: FW_NORMAL), .heading: font(points: 24, weight: FW_SEMIBOLD),
                                                   .caption: font(points: 8, weight: FW_NORMAL)]
        faces = made.compactMapValues { $0 }
        icon = Self.iconFont(height: -MulDiv(48, dpi, 72))
    }

    /// iconFont is Segoe Fluent Icons (Windows 11), else Segoe MDL2 Assets (Windows 10): both carry QRCode at U+ED14.
    private static func iconFont(height: Int32) -> HFONT? {
        for name in ["Segoe Fluent Icons", "Segoe MDL2 Assets"] {
            guard let font = CreateFontW(height, 0, 0, 0, FW_NORMAL, 0, 0, 0, DWORD(DEFAULT_CHARSET), DWORD(OUT_DEFAULT_PRECIS),
                                         DWORD(CLIP_DEFAULT_PRECIS), DWORD(CLEARTYPE_QUALITY), DWORD(DEFAULT_PITCH),
                                         Array(name.utf16) + [0]) else { continue }
            // GDI substitutes a missing face silently, so ask which one it chose
            let dc = GetDC(nil)
            let previous = SelectObject(dc, font)
            var chosen = [WCHAR](repeating: 0, count: Int(LF_FACESIZE))
            GetTextFaceW(dc, Int32(chosen.count), &chosen)
            SelectObject(dc, previous)
            ReleaseDC(nil, dc)
            if String(decodingCString: chosen, as: UTF16.self) == name { return font }
            DeleteObject(font)
        }
        return nil
    }

    /// ended is a step whose code can no longer be used, which Show New Code replaces.
    private var ended: Bool {
        switch model.step {
        case .expired, .closed, .declined, .refused: true
        default: false
        }
    }

    /// showCode asks for a new code for `address`, host or host:port, replacing the one on screen; empty takes the
    /// flow's default.
    private func showCode(address: String) {
        showing?.cancel()
        showing = Task { @MainActor in await model.show(address: address) }
    }

    /// syncAddresses refills the address list when the flow's choices change, puts the first code's address in the field
    /// and leaves the field to the user after that.
    private func syncAddresses() {
        let combo = item(.address)
        if model.addresses != addresses {
            addresses = model.addresses
            SendMessageW(combo, UINT(CB_RESETCONTENT), 0, 0)
            for address in addresses { addString(address, to: combo, message: CB_ADDSTRING) }
            if let committed { SetWindowTextW(combo, Array(committed.utf16) + [0]) }
        }
        if committed == nil, !model.address.isEmpty {
            committed = model.address
            if let row = addresses.firstIndex(of: model.address) {
                SendMessageW(combo, UINT(CB_SETCURSEL), WPARAM(row), 0)
            } else {
                SetWindowTextW(combo, Array(model.address.utf16) + [0])
            }
        }
        setText(.endpoint, model.address.isEmpty ? "" : L10n.t("phone.window.endpoint", ["port": "\(model.port)", "user": model.user]))
    }

    /// render shows the model's step: the code and its countdown, why there is none, the phone asking to be added, or
    /// the added phone.
    private func render() {
        guard let window else { return }
        let step = model.step
        var added = false, asking = false
        switch step {
        case .issued(let code, _):
            qr = PairingQR.modules(code.url)
        case .added(let name):
            added = true
            qr = nil
            setText(.check, "\u{2714}")
            setText(.added, L10n.t("phone.window.added", ["name": name]))
        case let .confirming(name, digits, _):
            asking = true
            qr = nil
            setText(.check, "\(digits.prefix(3)) \(digits.suffix(3))")
            setText(.added, L10n.t("phone.window.asks", ["name": name]))
        default:
            qr = nil
        }
        let code = !added && !asking
        syncAddresses()
        for control in [Control.prompt, .connects, .address, .endpoint, .status, .caution, .copy] {
            ShowWindow(item(control), code ? SW_SHOW : SW_HIDE)
        }
        // an ended code has one way on, Show New Code, which takes the address in the box
        ShowWindow(item(.update), code && !ended ? SW_SHOW : SW_HIDE)
        for control in [Control.added, .check] { ShowWindow(item(control), code ? SW_HIDE : SW_SHOW) }
        for control in [Control.decline, .confirm] { ShowWindow(item(control), asking ? SW_SHOW : SW_HIDE) }
        ShowWindow(item(.cancel), asking ? SW_HIDE : SW_SHOW)
        stale = false
        ShowWindow(item(.stale), SW_HIDE)
        EnableWindow(item(.copy), qr != nil)
        setText(.cancel, added ? L10n.t("phone.window.done") : L10n.t("common.cancel"))
        ShowWindow(item(.renew), ended ? SW_SHOW : SW_HIDE)
        tick()
        var area = qrPixels
        InvalidateRect(window, &area, true)
        restale()
    }

    /// tick updates the status line, whose countdown moves each second.
    private func tick() {
        switch model.step {
        case .issued(_, let expires):
            setText(.status, L10n.t("phone.window.expiresIn", ["time": AddPhoneModel.remaining(until: expires, now: Date())]))
            setText(.caution, model.refusedAttempt.map { L10n.t("phone.window.stillWorks", ["problem": $0]) }
                ?? model.hostProblem.map { L10n.t("phone.window.hostProblem", ["problem": $0.summary]) }
                ?? L10n.t("phone.window.anyone"))
        case .preparing:
            setText(.status, L10n.t("phone.preparing"))
            setText(.caution, "")
        case .refused(let reason):
            setText(.status, L10n.t("phone.window.refused"))
            setText(.caution, "\(reason).")
        case .expired:
            setText(.status, L10n.t("phone.window.expired"))
            setText(.caution, "")
        case .closed:
            setText(.status, L10n.t("phone.closed"))
            setText(.caution, "")
        case .declined(let name):
            setText(.status, L10n.t("phone.declined", ["name": name]))
            setText(.caution, "")
        case .added, .confirming:
            break
        }
    }

    private var qrPixels: RECT {
        RECT(left: scaled(Self.qrFrame.left), top: scaled(Self.qrFrame.top), right: scaled(Self.qrFrame.right), bottom: scaled(Self.qrFrame.bottom))
    }

    /// paint draws the code black on white whatever the chrome, whole modules only, so a camera reads it.
    fileprivate func paint() {
        guard let window else { return }
        var paint = PAINTSTRUCT()
        guard let dc = BeginPaint(window, &paint) else { return }
        defer { EndPaint(window, &paint) }
        if case .added = model.step { return }
        if case .confirming = model.step { return }
        if stale { return }
        var area = qrPixels
        FillRect(dc, &area, HBRUSH(OpaquePointer(GetStockObject(WHITE_BRUSH))))
        if qr == nil, ended, let icon {
            let previous = SelectObject(dc, icon)
            SetBkMode(dc, TRANSPARENT)
            SetTextColor(dc, 0x00C8C8C8)
            var glyph: [WCHAR] = [0xED14, 0]
            DrawTextW(dc, &glyph, 1, &area, UINT(DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOPREFIX))
            SelectObject(dc, previous)
        }
        guard let qr, !qr.isEmpty else { return }
        let module = (area.right - area.left) / Int32(qr.count)
        let inset = (area.right - area.left - module * Int32(qr.count)) / 2
        let black = HBRUSH(OpaquePointer(GetStockObject(BLACK_BRUSH)))
        for (y, row) in qr.enumerated() {
            for (x, dark) in row.enumerated() where dark {
                var cell = RECT(left: area.left + inset + Int32(x) * module, top: area.top + inset + Int32(y) * module,
                                right: area.left + inset + Int32(x + 1) * module, bottom: area.top + inset + Int32(y + 1) * module)
                FillRect(dc, &cell, black)
            }
        }
    }

    fileprivate func command(_ id: Int32, notification: Int32) {
        switch Control(rawValue: id) {
        // a pick from the list is a choice, so it makes a code at once; typing waits for Update QR
        case .address where notification == CBN_SELCHANGE:
            let row = Int(SendMessageW(item(.address), UINT(CB_GETCURSEL), 0, 0))
            guard addresses.indices.contains(row) else { return }
            SetWindowTextW(item(.address), Array(addresses[row].utf16) + [0])
            if addresses[row] != committed { update(addresses[row]) }
            restale()
        case .address where notification == CBN_EDITCHANGE: restale()
        case .update: update(typedAddress)
        case .renew: update(typedAddress)
        case .confirm: model.answer(add: true)
        case .decline: model.answer(add: false)
        case .copy:
            if case .issued(let code, _) = model.step { Clipboard.write(Array(code.url.utf16) + [0], owner: window, concealed: true) }
        case .cancel: close()
        default:
            if id == Int32(IDCANCEL) { close() }
            // Enter, which the message loop turns into IDOK, is Update QR, or Show New Code once the code ended
            if id == Int32(IDOK), IsWindowVisible(item(.update)) || IsWindowVisible(item(.renew)) { update(typedAddress) }
        }
    }

    fileprivate func timerFired() { tick() }

    /// dpiChanged lays the dialog out again at `newDPI`.
    fileprivate func dpiChanged(_ newDPI: UInt32, suggested: RECT) {
        guard let window else { return }
        dpi = Int32(newDPI)
        let previous = faces, previousIcon = icon
        makeFonts()
        SetWindowPos(window, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        nt_window_icons(UnsafeMutableRawPointer(window))
        for (control, frame, face) in placed {
            SendMessageW(control, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: faces[face]))), 0)
            MoveWindow(control, scaled(frame.left), scaled(frame.top), scaled(frame.right - frame.left), scaled(frame.bottom - frame.top), true)
        }
        if let combo = item(.address) { setEditMargins(combo) }
        for font in previous.values { DeleteObject(font) }
        if let previousIcon { DeleteObject(previousIcon) }
        InvalidateRect(window, nil, true)
    }

    /// close removes a code still live and gives Settings back.
    public func close() {
        guard let window else { return }
        self.window = nil
        KillTimer(window, Self.timer)
        showing?.cancel()
        model.changed = {}
        let model = model
        Task { @MainActor in await model.close() }
        if let owner {
            EnableWindow(owner, true)
            SetForegroundWindow(owner)
        }
        DestroyWindow(window)
        for font in faces.values { DeleteObject(font) }
        faces = [:]
        if let icon { DeleteObject(icon) }
        icon = nil
        Self.current = nil
    }
}

private let addPhoneWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        switch message {
        case UINT(WM_COMMAND):
            AddPhoneWindow.current?.command(Int32(wParam & 0xFFFF), notification: Int32(wParam >> 16 & 0xFFFF))
            return 0
        case UINT(WM_PAINT):
            guard let current = AddPhoneWindow.current else { return DefWindowProcW(window, message, wParam, lParam) }
            current.paint()
            return 0
        case UINT(WM_TIMER):
            AddPhoneWindow.current?.timerFired()
            return 0
        case UINT(WM_DPICHANGED):
            if let suggested = UnsafePointer<RECT>(bitPattern: UInt(lParam)) {
                AddPhoneWindow.current?.dpiChanged(UInt32(wParam >> 16 & 0xFFFF), suggested: suggested.pointee)
            }
            return 0
        case UINT(WM_CLOSE):
            AddPhoneWindow.current?.close()
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}
