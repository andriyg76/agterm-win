import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// TrayApp owns the icon: a hidden window that takes its clicks, the picture and tooltip of the server's state, the menu
/// and what its items do. The server's state is read off the main thread every few seconds while the menu is open or a
/// start or stop is under way, and less often otherwise.
@MainActor
final class TrayApp {
    static let shared = TrayApp()
    nonisolated static let className = "agterm-server-tray"
    /// openMessage is what a second start posts to the running icon.
    nonisolated static let openMessage = UINT(WM_APP + 2)
    /// openWindowMessage is what a second start with --open posts: the window instead of the menu.
    nonisolated static let openWindowMessage = UINT(WM_APP + 3)
    nonisolated static let paths: ServerTrayPaths = {
        let environment = ProcessInfo.processInfo.environment
        let folder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        let native = folder.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? folder.path
        return ServerTrayPaths(folder: native.replacingOccurrences(of: "/", with: "\\"),
                               profile: environment["AGTERM_SERVER_HOME"].flatMap { $0.isEmpty ? nil : $0 }
                                   ?? environment["USERPROFILE"] ?? "")
    }()

    private static let iconMessage = UINT(WM_APP + 1)
    /// NIN_SELECT and NIN_KEYSELECT, macros built on WM_USER that the importer does not bring over.
    private static let selected = Int32(WM_USER), keySelected = Int32(WM_USER) | 1, balloonClicked = Int32(WM_USER) + 5
    /// NIF_SHOWTIP and NOTIFYICON_VERSION_4, spelled out for the same reason.
    private static let showTip = UINT(0x80), version4 = UINT(4)
    private static let iconID: UINT = 1
    private static let pollTimer = UINT_PTR(1)

    enum Command: UINT {
        case open = 100, pair, update, restart, stop, start, signIn, openAgterm, openLog, quit
    }

    private var window: HWND?
    private var status = ServerTrayStatus(state: .stopped, version: "")
    private var lastFailure: String?
    /// busy is a start or stop under way; the probe leaves its state alone until it ends.
    private var busy: ServerTrayStatus.State?
    private var probing = false
    /// introduced is whether the first-run notification was shown; a marker file in the state directory keeps it.
    private var introduced = FileManager.default.fileExists(atPath: TrayApp.paths.state + #"\agterm-server-tray.introduced"#)
    private var iconAdded = false
    private var taskbarCreated: UINT = 0
    private var icons: [String: HICON] = [:]
    /// pairing is whether Pair a phone was open at the last reading, so its close lists the phones again.
    private var pairing = false

    func start() {
        let instance = GetModuleHandleW(nil)
        var windowClass = WNDCLASSEXW()
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.lpfnWndProc = trayWindowProcedure
        windowClass.hInstance = instance
        let name = Array(Self.className.utf16) + [0]
        name.withUnsafeBufferPointer {
            windowClass.lpszClassName = $0.baseAddress
            _ = RegisterClassExW(&windowClass)
        }
        // a top-level window that is never shown: a message-only one would miss TaskbarCreated, which Explorer broadcasts
        window = CreateWindowExW(0, name, name, 0, 0, 0, 0, 0, nil, nil, instance, nil)
        taskbarCreated = RegisterWindowMessageW(Array("TaskbarCreated".utf16) + [0])
        status.version = installedVersion()
        applyTheme()
        addIcon()
        refresh()
        SetTimer(window, Self.pollTimer, 15_000, nil)
        log(.debug, "agterm-server-tray started for \(Self.paths.folder)")
    }

    // MARK: the state

    /// refresh reads the server's state off the main thread and shows it.
    func refresh() {
        guard !probing else { return }
        probing = true
        let paths = Self.paths, failure = lastFailure
        let serverStarted = Self.started(paths.server)
        let serverRuns = serverStarted != nil
        let agtermRuns = Self.agtermRuns()
        Task.detached {
            let reading = ServerTrayProbe.read(socket: paths.socket, serverRuns: serverRuns, agtermRuns: agtermRuns, lastFailure: failure)
            await MainActor.run { TrayApp.shared.show(reading, since: serverStarted) }
        }
    }

    private func show(_ reading: ServerTrayProbe.Reading, since: Date?) {
        probing = false
        status.since = since
        if let busy {
            status.state = busy
        } else {
            status.state = reading.state
            if case .running = reading.state { lastFailure = nil }
        }
        if let version = reading.version { status.version = version }
        updateIcon()
        if !introduced { introduce() }
        ServerWindow.current?.update(status)
        let pairingNow = AddPhoneWindow.current != nil
        if pairing, !pairingNow { ServerWindow.current?.refreshPhones() }
        pairing = pairingNow
        SetTimer(window, Self.pollTimer, pollInterval, nil)
    }

    /// pollInterval is short while a start or stop is under way or the window shows the state, long otherwise.
    private var pollInterval: UINT { busy != nil ? 1_000 : ServerWindow.current != nil || pairing ? 2_000 : 15_000 }

    /// windowAsked does what a button of the window asks, as the menu item of the same name does.
    func windowAsked(_ command: Command) { perform(command) }

    private func installedVersion() -> String {
        let output = Self.run(Self.paths.server, ["--version"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? "" : output
    }

    // MARK: the icon

    private func addIcon() {
        var data = notifyData()
        data.uFlags = UINT(NIF_ICON | NIF_TIP | NIF_MESSAGE) | Self.showTip
        iconAdded = Shell_NotifyIconW(DWORD(NIM_ADD), &data)
        data.uVersion = Self.version4
        Shell_NotifyIconW(DWORD(NIM_SETVERSION), &data)
    }

    private func updateIcon() {
        guard iconAdded else { return addIcon() }
        var data = notifyData()
        data.uFlags = UINT(NIF_ICON | NIF_TIP) | Self.showTip
        Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
    }

    /// introduce shows the first-run notification once, after the first reading, so it can say the server is stopped.
    private func introduce() {
        introduced = true
        FileManager.default.createFile(atPath: Self.paths.state + #"\agterm-server-tray.introduced"#, contents: nil)
        let words = ServerTray.introduction(status)
        var data = notifyData()
        data.uFlags = UINT(NIF_INFO)
        data.dwInfoFlags = DWORD(NIIF_INFO)
        Self.copy(words.title, into: &data.szInfoTitle)
        Self.copy(words.text, into: &data.szInfo)
        Shell_NotifyIconW(DWORD(NIM_MODIFY), &data)
    }

    private static func copy<T>(_ text: String, into field: inout T) {
        let units = Array(text.utf16.prefix(MemoryLayout<T>.size / 2 - 1)) + [0]
        withUnsafeMutableBytes(of: &field) { raw in
            units.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
    }

    private func notifyData() -> NOTIFYICONDATAW {
        var data = NOTIFYICONDATAW()
        data.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        data.hWnd = window
        data.uID = Self.iconID
        data.uCallbackMessage = Self.iconMessage
        data.hIcon = icon(ServerTray.icon(status))
        Self.copy(ServerTray.tooltip(status), into: &data.szTip)
        return data
    }

    /// icon loads the state's picture for the taskbar's light or dark theme, at the size the notification area takes.
    private func icon(_ state: ServerTray.Icon) -> HICON? {
        let name = "\(state.rawValue)-\(Self.lightTaskbar() ? "light" : "dark")"
        if let loaded = icons[name] { return loaded }
        let file = Self.paths.folder + #"\resources\server-tray\"# + name + ".ico"
        let size = GetSystemMetrics(SM_CXSMICON)
        let handle = LoadImageW(nil, Array(file.utf16) + [0], UINT(IMAGE_ICON), size, size, UINT(LR_LOADFROMFILE))
        let loaded = handle.map { HICON(OpaquePointer($0)) }
        if loaded == nil { log(.warn, "no icon at \(file): error \(GetLastError())") }
        icons[name] = loaded
        return loaded
    }

    private func applyTheme() {
        nt_set_app_dark(Self.lightTaskbar() ? 0 : 1)
    }

    /// lightTaskbar is Windows' mode for the taskbar and its menus (Settings ▸ Personalization ▸ Colors), apart from apps'.
    private static func lightTaskbar() -> Bool {
        var value: DWORD = 0
        var size = DWORD(MemoryLayout<DWORD>.size)
        let read = RegGetValueW(HKEY_CURRENT_USER, Array(#"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"#.utf16) + [0],
                                Array("SystemUsesLightTheme".utf16) + [0], DWORD(RRF_RT_REG_DWORD), nil, &value, &size)
        return read == ERROR_SUCCESS && value != 0
    }

    fileprivate func themeChanged() {
        icons.values.forEach { DestroyIcon($0) }
        icons = [:]
        applyTheme()
        updateIcon()
    }

    fileprivate func taskbarRestarted(_ message: UINT) -> Bool {
        guard message == taskbarCreated, taskbarCreated != 0 else { return false }
        iconAdded = false
        addIcon()
        return true
    }

    // MARK: the menu

    fileprivate func clicked(_ event: UINT, at point: POINT) {
        switch Int32(event) {
        // as the mock-ups have it: a left click or Enter opens the window, a right click or the Menu key the menu
        case Self.selected, Self.keySelected: openWindow()
        case WM_CONTEXTMENU: showMenu(at: point)
        case Self.balloonClicked: Self.open("ms-settings:taskbar")
        default: break
        }
    }

    fileprivate func showMenu(at point: POINT? = nil) {
        refresh()
        guard let menu = CreatePopupMenu() else { return }
        defer { DestroyMenu(menu) }
        append(menu, ServerTray.title(status), id: 0, flags: UINT(MF_STRING | MF_DISABLED))
        append(menu, ServerTray.summary(status), id: 0, flags: UINT(MF_STRING | MF_DISABLED))
        let signIn = signInEnabled()
        for section in ServerTray.menu(status, signIn: signIn, agtermInstalled: Self.agtermPath() != nil) {
            AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
            for item in section {
                var flags = UINT(MF_STRING)
                if case .signIn(let on) = item {
                    if on { flags |= UINT(MF_CHECKED) }
                    // switching both starts at sign-in is the window's, with install's own command (#948 (e), (f))
                    flags |= UINT(MF_GRAYED)
                }
                append(menu, ServerTray.label(item), id: command(item).rawValue, flags: flags)
            }
        }
        SetMenuDefaultItem(menu, Command.open.rawValue, 0)
        var at = point ?? POINT()
        if point == nil { GetCursorPos(&at) }
        // the classic pair around a tray menu: in front, so a click elsewhere closes it, and a message after it
        SetForegroundWindow(window)
        let chosen = nt_track_menu(UnsafeMutableRawPointer(menu), UnsafeMutableRawPointer(window), at.x, at.y)
        PostMessageW(window, UINT(WM_NULL), 0, 0)
        if chosen > 0, let command = Command(rawValue: UINT(chosen)) { perform(command) }
    }

    private func append(_ menu: HMENU, _ text: String, id: UINT, flags: UINT) {
        AppendMenuW(menu, flags, UINT_PTR(id), Array(text.utf16) + [0])
    }

    private func command(_ item: ServerTray.Item) -> Command {
        switch item {
        case .open: .open
        case .pair: .pair
        case .update: .update
        case .restart: .restart
        case .stop: .stop
        case .start: .start
        case .signIn: .signIn
        case .openAgterm: .openAgterm
        case .openLog: .openLog
        case .quit: .quit
        }
    }

    private func perform(_ command: Command) {
        switch command {
        case .open: openWindow()
        case .pair: pair()
        case .update: break
        case .restart: restart()
        case .stop: confirmStop()
        case .start: startServer()
        case .signIn: break
        case .openAgterm: if let agterm = Self.agtermPath() { Self.open(agterm) }
        case .openLog: Self.open(Self.paths.log)
        case .quit: quit()
        }
    }

    // MARK: what the items do

    fileprivate func openWindowFromStart() { openWindow() }

    private func openWindow() {
        ServerWindow.show(status: status, signIn: signInEnabled(), phones: PhonesModel.live(redeemer: redeemer()))
        refresh()
    }

    private func pair() {
        pairing = true
        AddPhoneWindow.show(owner: ServerWindow.current?.handle, flow: AddPhoneModel(settings: PhonesModel.live(redeemer: redeemer())))
    }

    private func redeemer() -> String? {
        FileManager.default.fileExists(atPath: Self.paths.agtermctl) ? Self.paths.agtermctl : nil
    }

    private func startServer() {
        busy = .starting
        lastFailure = nil
        refreshShown()
        let server = Self.paths.server
        Task.detached {
            let result = TrayApp.run(server, ["start"])
            await MainActor.run { TrayApp.shared.started(result) }
        }
    }

    private func started(_ result: (status: Int32, output: String)) {
        busy = nil
        if result.status != 0 {
            let reason = result.output.split(whereSeparator: \.isNewline).last.map(String.init) ?? "agterm-server start exited with \(result.status)"
            lastFailure = reason
            log(.warn, "starting agterm-server failed: \(reason)")
        }
        refresh()
    }

    private func confirmStop() {
        guard let question = ServerTray.stopQuestion(status) else { return stopServer(thenStart: false) }
        // Cancel has the focus, so Enter does not stop the server by accident
        let answer = MessageBoxW(dialogOwner, Array(question.utf16) + [0], Array("Stop agterm-server?".utf16) + [0],
                                 UINT(MB_OKCANCEL | MB_ICONQUESTION | MB_DEFBUTTON2))
        if answer == IDOK { stopServer(thenStart: false) }
    }

    private func restart() { stopServer(thenStart: true) }

    /// stopServer asks the server to stop, which saves first, and waits for it to exit; a server that does not stop is
    /// reported, not killed: install and uninstall are what end one by force.
    private func stopServer(thenStart: Bool) {
        busy = .stopping
        refreshShown()
        let paths = Self.paths
        Task.detached {
            var stopped = ControlSocketCall.send(ControlRequest(cmd: .serverStop), socketPath: paths.socket, timeoutSeconds: 5)?.ok == true
            if stopped {
                let deadline = Date().addingTimeInterval(10)
                while Date() < deadline, TrayApp.processRuns(paths.server) { Thread.sleep(forTimeInterval: 0.2) }
                stopped = !TrayApp.processRuns(paths.server)
            }
            await MainActor.run { TrayApp.shared.stopped(stopped, thenStart: thenStart) }
        }
    }

    private func stopped(_ stopped: Bool, thenStart: Bool) {
        busy = nil
        if !stopped {
            log(.warn, "agterm-server did not stop on request")
            let text = "agterm-server did not stop. Its log may say why."
            MessageBoxW(dialogOwner, Array(text.utf16) + [0], Array("agterm-server".utf16) + [0], UINT(MB_OK | MB_ICONWARNING))
        }
        if stopped, thenStart { return startServer() }
        refresh()
    }

    /// dialogOwner is the window a question belongs to: the server window when it is open, so it waits on the answer.
    private var dialogOwner: HWND? { ServerWindow.current?.handle ?? window }

    private func refreshShown() {
        status.state = busy ?? status.state
        updateIcon()
        ServerWindow.current?.update(status)
        SetTimer(window, Self.pollTimer, 1_000, nil)
    }

    /// signInEnabled is whether the server starts at sign-in: this account's logon task agterm-server-USER@DOMAIN or the
    /// Run value agterm-server, as install registers them. The icon's own Run value is not the switch's.
    private func signInEnabled() -> Bool {
        let environment = ProcessInfo.processInfo.environment
        let task = "agterm-server-\(environment["USERNAME"] ?? "")@\(environment["USERDOMAIN"] ?? "")"
        if Self.run(Self.system32 + "schtasks.exe", ["/Query", "/TN", task]).status == 0 { return true }
        return Self.run(Self.system32 + "reg.exe", ["query", #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#, "/v", "agterm-server"]).status == 0
    }

    fileprivate func quit() {
        var data = notifyData()
        Shell_NotifyIconW(DWORD(NIM_DELETE), &data)
        KillTimer(window, Self.pollTimer)
        AddPhoneWindow.current?.close()
        ServerWindow.current?.close()
        PostQuitMessage(0)
    }

    // MARK: processes and files

    nonisolated private static let system32 = (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#) + #"\System32\"#

    /// run runs `path` with no window and returns its exit code and output.
    nonisolated static func run(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    nonisolated static func processRuns(_ image: String) -> Bool { !processes(image: image).isEmpty }

    /// started is when the oldest running process of `image` started, nil when none runs.
    nonisolated static func started(_ image: String) -> Date? {
        let starts = processes(image: image).compactMap { pid -> Date? in
            guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
            defer { CloseHandle(process) }
            var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
            guard GetProcessTimes(process, &created, &exited, &kernel, &user) else { return nil }
            // FILETIME counts 100 ns from 1601; Unix time starts 11644473600 s later
            let ticks = UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
            return Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
        }
        return starts.min()
    }

    /// agtermRuns is agterm on this PC running, which serves the sessions whenever agterm-server does not.
    nonisolated static func agtermRuns() -> Bool {
        processes(matching: { $0.lowercased().hasSuffix(#"\agterm.exe"#) }).count > 0
    }

    /// agtermPath is agterm's exe when it is installed for this user, or its Store alias.
    static func agtermPath() -> String? {
        let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"] ?? ""
        guard !local.isEmpty else { return nil }
        return [local + #"\Programs\agterm\agterm.exe"#, local + #"\Microsoft\WindowsApps\agterm.exe"#]
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    static func open(_ path: String) {
        ShellExecuteW(nil, Array("open".utf16) + [0], Array(path.utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }

    nonisolated private static func processes(image: String) -> [DWORD] {
        processes(matching: { $0.lowercased() == image.lowercased() })
    }

    nonisolated private static func processes(matching: (String) -> Bool) -> [DWORD] {
        let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0)
        guard snapshot != INVALID_HANDLE_VALUE else { return [] }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var found: [DWORD] = []
        var more = Process32FirstW(snapshot, &entry)
        while more {
            if let path = imagePath(entry.th32ProcessID), matching(path) { found.append(entry.th32ProcessID) }
            more = Process32NextW(snapshot, &entry)
        }
        return found
    }

    nonisolated private static func imagePath(_ pid: DWORD) -> String? {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return nil }
        defer { CloseHandle(process) }
        var buffer = [WCHAR](repeating: 0, count: 32768)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(process, 0, &buffer, &size) else { return nil }
        return String(decoding: buffer[..<Int(size)], as: UTF16.self)
    }

    fileprivate static func handle(_ window: HWND?, _ message: UINT, _ wParam: WPARAM, _ lParam: LPARAM) -> LRESULT? {
        let app = TrayApp.shared
        switch message {
        case iconMessage:
            // NOTIFYICON_VERSION_4: the event in lParam's low word, the anchor point in wParam
            let point = POINT(x: Int32(Int16(truncatingIfNeeded: wParam & 0xFFFF)), y: Int32(Int16(truncatingIfNeeded: (wParam >> 16) & 0xFFFF)))
            app.clicked(UINT(lParam & 0xFFFF), at: point)
            return 0
        case openMessage:
            app.showMenu()
            return 0
        case openWindowMessage:
            app.openWindowFromStart()
            return 0
        case UINT(WM_TIMER):
            app.refresh()
            return 0
        case UINT(WM_SETTINGCHANGE):
            if let name = UnsafePointer<WCHAR>(bitPattern: UInt(lParam)), String(decodingCString: name, as: UTF16.self) == "ImmersiveColorSet" {
                app.themeChanged()
            }
            return 0
        case UINT(WM_DESTROY):
            app.quit()
            return 0
        default:
            return app.taskbarRestarted(message) ? 0 : nil
        }
    }
}

private let trayWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated { TrayApp.handle(window, message, wParam, lParam) } ?? DefWindowProcW(window, message, wParam, lParam)
}
