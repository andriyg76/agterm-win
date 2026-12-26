import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

private let nativeOutputMessage = UINT(WM_APP + 11)
private let nativeExitMessage = UINT(WM_APP + 12)
// the window procedure finds its terminal here; a terminal is in it from its window's creation to its destruction
private nonisolated(unsafe) var terminals: [HWND: NativeTerminal] = [:]

/// NativeTerminal runs a program under ConPTY, parses its output with libghostty-vt, and draws it with
/// Direct2D and DirectWrite. It is a top-level window for `-- <command>` or a child of NativeShell beside the sidebar.
@MainActor
final class NativeTerminal {
    private(set) var window: HWND?
    /// clipboardRequester is this terminal to ClipboardWrites, which keeps one prompt open per terminal.
    let clipboardRequester = Foundation.UUID()
    private var terminal: OpaquePointer?
    private var console: PseudoConsole?
    /// launching is set while the program's ConPTY and process are created off the main thread; input meanwhile waits
    /// in `launchInput`, and an exit that arrives before the console in `launchExit`.
    private(set) var launching = false
    private var launchInput = Data()
    private var launchExit: DWORD?
    /// onLaunched runs once, when the started program is running or failed to start (its reason).
    var onLaunched: ((String?) -> Void)?
    /// loginGate is a server pane's window's turn for ssh logins (#864): its program starts when its turn comes, and the
    /// turn passes on once the attach reports its role (the login got through), or at its exit.
    var loginGate: (() -> LoginPause?)?
    /// loginReportsRole is false for an attach without leadership (a scratch), which reports none: its turn passes on
    /// `loginTextDelay` after it first shows text. The console's own start-up sequences show none.
    var loginReportsRole = true
    private var loginTurn: LoginPause.Login?
    private var loginShowedText = false
    private static let loginTextDelay: Duration = .seconds(3)
    private var grid = (columns: Int32(0), rows: Int32(0))
    private var highSurrogate: UInt16?
    private(set) var points = NativeMenu.defaultPoints
    private var clicks = (count: 0, time: Int32(0), x: Int32(0), y: Int32(0))
    private var reportingButton: Int32?
    private var lastMotionCell = (column: Int32(0), row: Int32(0))
    // a generation per started program, so output or an exit still queued from the previous one is dropped
    private var generation = 0
    /// perfKey and perfStart are performance counter ticks (#892): a key not yet followed by output, a program not yet
    /// printing; 0 while the counters are off.
    private var perfKey: UInt64 = 0
    private var perfStart: UInt64 = 0
    private var lastMatch: ScrollbackSearch.Match?
    private let pendingLock = NSLock()
    nonisolated(unsafe) private var pending = Data()
    nonisolated(unsafe) private var acceptedGeneration = 0
    private let testScreen = ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_SCREEN"]
    /// theme and fontFamily are what every terminal draws with, a new one included; the shell sets them from Settings.
    static var theme: TerminalTheme?
    static var fontFamily: String?
    /// cursor is the cursor every terminal starts a screen with: Settings ▸ Appearance's over ghostty.conf's.
    static var cursor = TerminalCursorConfig()
    /// rightClickPastes and scrollLines are Settings ▸ General's, for every terminal.
    static var rightClickPastes = false
    static var scrollLines = GeneralSettings.defaultScrollLines
    /// onExit runs with the exit code when the started program exits.
    var onExit: ((Int) -> Void)?
    /// started is whether a program was ever started here, `TerminalSurface.isRealized`.
    private(set) var started = false
    private(set) var paneToken = ""
    fileprivate let ownProgressToken = Foundation.UUID().uuidString
    /// backedByZmx is whether this pane's program runs under a Live sessions daemon.
    var backedByZmx = false
    /// shellProcessID is the pane's own program, nil under a Live sessions daemon, whose shell is not this process's child.
    var shellProcessID: UInt32? { backedByZmx ? nil : console.map { UInt32($0.processID) } }
    /// running is whether a program runs here or is being started.
    var running: Bool { console != nil || launching }
    /// onCloseKey, once the program has exited, takes the next key instead of dropping it: `overlay open --wait`.
    var onCloseKey: (() -> Void)?
    /// background is this terminal's own background as 0xRRGGBB over the theme's: an overlay's `--color`.
    var background: UInt32? {
        didSet { applyTheme() }
    }
    /// mute is the wash of this terminal's background over it, 0...1 with 0 none, which fades its text: the inactive pane
    /// of a split, or a pane behind a floating overlay (agtermCore `PaneMute`).
    var mute: Double = 0 {
        didSet { if mute != oldValue, let terminal { nt_set_mute(terminal, Float(mute)) } }
    }
    /// watermark is the session background this pane renders (#126); a color replaces the theme's background under `background`.
    var watermark: BackgroundWatermark? {
        didSet { if watermark != oldValue { applyWatermark() } }
    }
    /// onAttention runs when the program rings the bell.
    var onAttention: (() -> Void)?
    /// onNotification runs with the title and body of an OSC 9 or 777 notification.
    var onNotification: ((String, String) -> Void)?
    /// onProgress runs with each OSC 9;4 progress report the program sends; a feed hands on only its last one.
    var onProgress: ((ProgressReport) -> Void)?
    /// onNaming runs when the program's title or reported working directory changes.
    var onNaming: (() -> Void)?
    fileprivate let autoscrollTimer: UINT_PTR = 1
    fileprivate let blinkTimer: UINT_PTR = 2
    fileprivate let linkLabelTimer: UINT_PTR = 3
    /// linkLabel is the hovered link's target the pane shows, nil when none; see `updateLinkLabel`.
    private var linkLabel: String?
    // dropped files are typed as Linux paths into a program wsl.exe started
    private(set) var runsInWSL = false
    /// onWindowCommand takes the commands a terminal inside a window passes up (New and Close Session, Quit); without
    /// it those shortcuts are not taken and Quit closes the terminal's own window.
    var onWindowCommand: ((NativeMenu.Command) -> Void)?
    /// onWindowSteps takes a session step a held key's merged repeats ask for `steps` times at once, and answers whether
    /// it could: one switch to where those steps lead rather than one switch for each. Nil, or false, runs it once.
    var onWindowSteps: ((NativeMenu.Command, Int) -> Bool)?
    /// onFontSize takes a font command's new size, for a window that sizes all its terminals together.
    var onFontSize: ((Float) -> Void)?
    /// onLink takes a Ctrl+clicked web link or path and whether Shift was held; without it only a web link opens, in the browser.
    var onLink: ((String, Bool) -> Void)?
    /// passive makes this a HUD panel: it never takes the keyboard, and the pointer reaches it only while Ctrl is held
    /// over a link it shows, so every other click falls through to the pane under it.
    var passive = false
    /// accessMetrics are the cell metrics the panel's UI Automation links were measured in, nil before any.
    var accessMetrics: (width: Int32, height: Int32, padding: Int32)?
    /// labelPane is the pane showing a HUD panel's hovered link target where it shows its own, the one under the pointer:
    /// a panel a line or two high has no room for it beside its text.
    private weak var labelPane: NativeTerminal?
    /// sessionName names the session an `agterm://session/` link selects, for the hover label.
    var sessionName: ((Foundation.UUID) -> String?)?
    /// onFocus runs when the terminal takes the keyboard, so a split session knows which pane has it.
    var onFocus: (() -> Void)?
    /// onKeystroke runs for each key typed and each `session.type`, which clear an agent's status as a Mac's do.
    var onKeystroke: ((StatusKeystroke) -> Void)?
    /// onUserInput runs for each key typed and never for `session.type`, as a Mac's `onUserInput` carries the key for
    /// Badge reset.
    var onUserInput: ((StatusKeystroke) -> Void)?
    /// onLeadReport takes this pane's zmx client's role report, the raw `zmx-role;` title (agtermCore ZmxLeadNotice).
    var onLeadReport: ((String) -> Void)?
    /// onTakeLead runs for a key or a click on the lead cover.
    var onTakeLead: (() -> Void)?
    /// onHeldKey hands back the agent question the phone list holds for this pane; true when it did, so the key that
    /// did it types nothing (the Mac's HeldQuestionKey). Forwarded, an Esc would decline the question.
    var onHeldKey: (() -> Bool)?
    /// heldKey is the hand-back key, swallowed with its repeats until it is released.
    private var heldKey: Int32?
    /// pasteOrigin names the host this pane's program runs on, an agterm-server or another agterm, nil for this PC: a paste
    /// of files or an image there is copied to it first (upstream #1035).
    var pasteOrigin: (() -> String?)?
    /// pasteRelay names the relayed window (#763) this pane's program runs behind, which `pasteOrigin` hands the copy on to.
    var pasteRelay: (() -> Foundation.UUID?)?
    /// pasteHud is the panel over the pane's row a copy shows its progress and failure in.
    var pasteHud: (() -> NativeRemoteAttachHud)?
    /// pasteCopying is set while a paste's files or image are copied, so a second paste is refused until it answers.
    var pasteCopying = false
    /// reattach starts a fresh attach of this pane's daemon with `lead`; nil for a pane not under zmx.
    var reattach: ((ZmxLeadAttachment) -> Void)?
    /// goneRetry is this pane's attach run against a daemon the server announced but does not serve yet; goneRetrying is
    /// set while the running attach is that run's own, and any other start clears it. starts counts every start, so a
    /// retry waiting out its delay knows another start came first.
    var goneRetry = AttachGoneRetry()
    var goneRetrying = false
    private(set) var starts = 0
    /// reportedLead is whether the running attach reported its role, which an attach that got in always does.
    private(set) var reportedLead = false
    private(set) var startedAt = Date.distantPast
    /// exitScreen is the screen as the program left it at its last exit, before the exit's own notes.
    private(set) var exitScreen = ""
    /// leadCover covers the pane while another client leads its daemon, as a Mac's PaneLeadCover; keys and clicks then
    /// take the lead instead of reaching the program.
    var leadCover: (title: String, hint: String?)? {
        didSet {
            guard let terminal, leadCover?.title != oldValue?.title || leadCover?.hint != oldValue?.hint else { return }
            let title = leadCover.map { Array($0.title.utf16) + [0] }, hint = leadCover?.hint.map { Array($0.utf16) + [0] }
            title.withUnsafeOptionalBuffer { titlePointer in
                hint.withUnsafeOptionalBuffer { hintPointer in nt_set_cover(terminal, titlePointer, hintPointer) }
            }
        }
    }

    /// open runs `commandLine` in a top-level terminal window.
    static func open(commandLine: String) {
        nt_init_process()
        let terminal = NativeTerminal(parent: nil)
        ShowWindow(terminal.window, SW_SHOW)
        terminal.resize()
        terminal.start(commandLine)
    }

    init(parent: HWND?, points: Float = NativeMenu.defaultPoints) {
        self.points = points
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-native".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = nativeWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32513)) // IDC_IBEAM
            windowClass.hIcon = LoadIconW(instance, UnsafePointer<WCHAR>(bitPattern: 1))
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        let style = parent == nil ? DWORD(WS_OVERLAPPEDWINDOW) : DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(WS_CLIPSIBLINGS)
        guard let window = CreateWindowExW(DWORD(WS_EX_ACCEPTFILES), className, Array("agterm".utf16) + [0], style,
                                           CW_USEDEFAULT, CW_USEDEFAULT, 1100, 700, parent, nil, instance, nil) else {
            log(.error, "native: CreateWindowExW failed: \(GetLastError())")
            exit(1)
        }
        self.window = window
        terminals[window] = self
        // an elevated agterm still takes files dropped from a non-elevated Explorer (0x0049 is WM_COPYGLOBALDATA)
        for message in [UINT(WM_DROPFILES), UINT(WM_COPYDATA), 0x0049] { ChangeWindowMessageFilterEx(window, message, DWORD(MSGFLT_ALLOW), nil) }
        if parent == nil {
            nt_dark_title_bar(UnsafeMutableRawPointer(window), ChromePalette.recompute(theme: Self.theme).isDark ? 1 : 0)
            nt_window_icons(UnsafeMutableRawPointer(window))
        }
        var error = [UInt16](repeating: 0, count: 512)
        terminal = nt_create(UnsafeMutableRawPointer(window), Array((Self.fontFamily ?? "").utf16) + [0], points, &error, Int32(error.count))
        guard terminal != nil else {
            let reason = String(decodingCString: error, as: UTF16.self)
            log(.error, "native: \(reason)")
            nt_message_box(UnsafeMutableRawPointer(parent ?? window), Array(reason.utf16) + [0], Array("agterm".utf16) + [0], UINT(MB_ICONERROR))
            exit(1)
        }
        applyTheme()
    }

    /// applyTheme draws with `NativeTerminal.theme`, the built-in colors without one, and `NativeTerminal.cursor`.
    func applyTheme() {
        guard let terminal else { return }
        nt_set_cursor(terminal, Self.shimStyle(Self.cursor.shape), Self.cursor.startsBlinking ? 1 : 0)
        let theme = Self.theme, unset = UInt32.max
        var palette = [UInt32](repeating: unset, count: 256)
        for (index, color) in theme?.palette ?? [:] { palette[index] = color }
        palette.withUnsafeBufferPointer { entries in
            let solid = watermark?.kind == .color ? NativeOverlay.background(watermark?.colorHex) : nil
            nt_set_theme(terminal, theme?.foreground ?? unset, background ?? solid ?? theme?.background ?? unset, theme?.cursor ?? unset,
                         theme?.cursorText ?? unset, theme?.selectionBackground ?? unset, theme == nil ? nil : entries.baseAddress)
        }
    }

    /// shimStyle is `shape` as libghostty's GhosttyCursorStyle, which nt_set_cursor takes.
    private static func shimStyle(_ shape: TerminalCursorConfig.Shape) -> Int32 {
        switch shape {
        case .bar: 0
        case .block: 1
        case .underline: 2
        case .blockHollow: 3
        }
    }

    private func applyWatermark() {
        guard let terminal else { return }
        applyTheme()
        let mark = watermark
        let image = mark?.kind == .image ? mark?.imagePath.flatMap { WatermarkConfig.isValidImagePath($0) ? $0 : nil } : nil
        let text = mark?.kind == .text ? mark?.text.flatMap { WatermarkConfig.isValidText($0) ? $0 : nil } : nil
        let fit = mark?.fit.flatMap { BackgroundWatermark.Fit.allCases.firstIndex(of: $0) } ?? 0
        let position = mark?.position.flatMap { BackgroundWatermark.Position.allCases.firstIndex(of: $0) } ?? 4
        let tint = NativeOverlay.background(mark?.colorHex) ?? UInt32.max
        let wide = { (value: String?) in (value.map { Array($0.utf16) + [0] } ?? []) }
        let drawn = wide(image).withUnsafeBufferPointer { imagePath in
            wide(text).withUnsafeBufferPointer { characters in
                nt_set_watermark(terminal, image == nil ? nil : imagePath.baseAddress, text == nil ? nil : characters.baseAddress, tint,
                                 Float(mark?.opacity ?? 1), Int32(fit), Int32(position), mark?.repeats == true ? 1 : 0)
            }
        }
        if drawn == 0 { log(.warn, "native: session background \(mark?.kind.rawValue ?? "") could not be drawn: \(image ?? text ?? "")") }
    }

    /// applyFontFamily switches to `NativeTerminal.fontFamily` and refits the grid.
    func applyFontFamily() {
        guard let terminal else { return }
        nt_set_font_family(terminal, Array((Self.fontFamily ?? "").utf16) + [0])
        resize()
    }

    /// nativeFolder is `path` as CreateProcessW takes it. Foundation reads an origin's `/C:/Users/me` (a shell's OSC 7 form,
    /// which an attached row takes from its origin) as a folder, but CreateProcessW refuses it with ERROR_DIRECTORY.
    static func nativeFolder(_ path: String) -> String {
        URL(fileURLWithPath: path).withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? path
    }

    /// start replaces whatever ran in the terminal with `commandLine` on a fresh screen. The console and process are
    /// created on a worker thread: an antivirus scan of the executable can hold CreateProcessW for seconds, freezing the window.
    func start(_ commandLine: String, directory: String? = nil, environment: [String: String]? = nil) {
        let directory = directory.map(Self.nativeFolder)
        reset()
        goneRetrying = false
        reportedLead = false
        startedAt = Date()
        starts += 1
        started = true
        launching = true
        perfStart = PerfCounters.now()
        paneToken = environment?["AGTERM_PANE_ID"] ?? ""
        runsInWSL = TerminalInput.runsInWSL(commandLine)
        let generation = generation, columns = Int16(clamping: grid.columns), rows = Int16(clamping: grid.rows)
        nonisolated(unsafe) let window = window
        // weak: the reader thread can deliver ConPTY's last output after a closed pane's terminal is gone
        let onOutput: @Sendable (Data) -> Void = { [weak self] in self?.enqueue($0, generation: generation, window: window) }
        let onExit: @Sendable (DWORD) -> Void = { PostMessageW(window, nativeExitMessage, WPARAM($0), LPARAM(generation)) }
        let began = Date()
        let worker: @Sendable () -> Void = { [weak self] in
            let outcome: Result<PseudoConsole, Error> = Result {
                // a console Windows handed over (#908) already runs: the pane takes its handles instead of starting one
                if let handoff = DefaultTerminal.take(commandLine) {
                    return PseudoConsole(handoff: handoff, columns: columns, rows: rows, onOutput: onOutput, onExit: onExit)
                }
                if DefaultTerminal.isHandoff(commandLine) { throw PseudoConsole.Failure.handoffEnded }
                return try PseudoConsole(commandLine: commandLine, directory: directory, environment: environment, columns: columns, rows: rows,
                                         onOutput: onOutput, onExit: onExit)
            }
            nonisolated(unsafe) let launched = outcome
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let seconds = Date().timeIntervalSince(began)
                    guard let self, self.terminal != nil, generation == self.generation else {
                        if case .success(let console) = launched { console.close() }
                        return
                    }
                    self.launched(launched, commandLine: commandLine, columns: columns, rows: rows, seconds: seconds)
                }
            }
        }
        guard let gate = loginGate?() else { return Thread(block: worker).start() }
        Task { @MainActor [weak self] in
            // a held window's panes wait for its notice's Retry: starting them would ask the agent that just refused again
            let login = await gate.takeOnceAllowed()
            guard let self, self.terminal != nil, generation == self.generation else { return login.done() }
            self.loginTurn = login
            self.loginShowedText = false
            Thread(block: worker).start()
        }
    }

    /// screenLine is the visible screen as one line, so a message wrapped at the pane's edge reads whole.
    private func screenLine() -> String {
        guard let terminal else { return "" }
        let length = nt_screen_text(terminal, nil, 0)
        var text = [UInt16](repeating: 0, count: Int(length))
        nt_screen_text(terminal, &text, length)
        return String(String(decoding: text, as: UTF16.self).filter { !$0.isNewline })
    }

    private func passLoginTurn() {
        loginTurn?.done()
        loginTurn = nil
    }

    /// launched takes the worker's console, catching up on the input, resize and exit that came while it started.
    private func launched(_ outcome: Result<PseudoConsole, Error>, commandLine: String, columns: Int16, rows: Int16, seconds: Double) {
        launching = false
        let input = launchInput, earlyExit = launchExit
        launchInput = Data()
        launchExit = nil
        let notify = onLaunched
        onLaunched = nil
        switch outcome {
        case .success(let started):
            console = started
            log("native: started \(commandLine) at \(grid.columns)x\(grid.rows) in \(Int(seconds * 1000)) ms")
            if (Int16(clamping: grid.columns), Int16(clamping: grid.rows)) != (columns, rows) {
                started.resize(columns: Int16(clamping: grid.columns), rows: Int16(clamping: grid.rows))
            }
            if !input.isEmpty { started.write(input) }
            notify?(nil)
            if let earlyExit { exited(earlyExit, generation: generation) }
        case .failure(let error):
            log(.error, "native: start failed after \(Int(seconds * 1000)) ms: \(error)")
            passLoginTurn()
            feed(Data("\u{1b}[31m\(error)\u{1b}[0m\r\n".utf8))
            notify?("\(error)")
        }
    }

    /// write hands `data` to the program, holding it while the program is still being started.
    private func write(_ data: Data) {
        if launching {
            launchInput.append(data)
        } else {
            console?.write(data)
        }
    }

    /// show replaces whatever ran in the terminal with a dimmed line and no program.
    func show(notice: String) {
        reset()
        feed(Data("\u{1b}[2m\(notice)\u{1b}[0m\r\n".utf8))
    }

    /// show(sample:) draws `text`, terminal output with its own colors, in place of a program: the onboarding's look step
    /// shows it on the idle terminal, which is no session.
    func show(sample text: String) {
        reset()
        feed(Data(text.utf8))
    }

    private func reset() {
        console?.close()
        console = nil
        passLoginTurn()
        launching = false
        launchInput = Data()
        launchExit = nil
        generation += 1
        pendingLock.lock()
        pending = Data()
        acceptedGeneration = generation
        pendingLock.unlock()
        if let terminal { nt_reset(terminal) }
        applyTheme()
    }

    nonisolated private func enqueue(_ data: Data, generation: Int, window: HWND?) {
        pendingLock.lock()
        guard generation == acceptedGeneration else {
            pendingLock.unlock()
            return
        }
        let first = pending.isEmpty
        pending.append(data)
        pendingLock.unlock()
        PerfCounters.tally(.bytesRead, data.count)
        if first { PostMessageW(window, nativeOutputMessage, 0, 0) }
    }

    fileprivate func flush() {
        pendingLock.lock()
        let data = pending
        pending = Data()
        pendingLock.unlock()
        if !data.isEmpty, perfKey != 0 || perfStart != 0 {
            PerfCounters.record(.keyToFirstOutput, since: perfKey)
            PerfCounters.record(.startToFirstOutput, since: perfStart)
            perfKey = 0
            perfStart = 0
        }
        feed(data)
    }

    /// perfKeyPressed marks a key for the counters' key-to-output time; an earlier key still waiting keeps its tick.
    fileprivate func perfKeyPressed(_ key: WPARAM) {
        // a modifier alone writes nothing to the program
        guard PerfCounters.on, ![VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN, VK_CAPITAL].contains(Int32(truncatingIfNeeded: key)) else { return }
        PerfCounters.tally(.keys)
        if perfKey == 0 { perfKey = PerfCounters.now() }
    }

    private func feed(_ data: Data) {
        guard let terminal, !data.isEmpty else { return }
        let parsing = PerfCounters.now()
        defer { PerfCounters.record(.parse, since: parsing) }
        data.withUnsafeBytes { raw in
            nt_feed(terminal, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count), { context, bytes, length in
                guard let context, let bytes else { return }
                let reply = Data(bytes: bytes, count: Int(length))
                MainActor.assumeIsolated { Unmanaged<NativeTerminal>.fromOpaque(context).takeUnretainedValue().write(reply) }
            }, Unmanaged.passUnretained(self).toOpaque())
        }
        if let login = loginTurn, !loginReportsRole, !loginShowedText, screenLine().contains(where: { !$0.isWhitespace && $0 != "\0" }) {
            // the delay leaves time to answer the agent when the text is only a warning ssh prints first, and for a refusal
            loginShowedText = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.loginTextDelay)
                login.done()
                if let self, self.loginTurn === login { self.loginTurn = nil }
            }
        }
        if nt_take_attention(terminal) != 0 { onAttention?() }
        if let notification = takeNotification() { onNotification?(notification.title, notification.body) }
        var progressState: Int32 = 0, percent: Int32 = 0
        if nt_take_progress(terminal, &progressState, &percent) != 0,
           let report = ProgressReport(state: Int(progressState), progress: Int(percent)) { onProgress?(report) }
        if let text = takeClipboard() { ClipboardWrites.shared.request(text, from: self) }
        if nt_take_naming(terminal) != 0 { onNaming?() }
        if let report = takeLeadReport() {
            reportedLead = true
            passLoginTurn()
            onLeadReport?(report)
        }
    }

    private func takeLeadReport() -> String? {
        guard let terminal else { return nil }
        let length = nt_take_lead_report(terminal, nil, 0)
        guard length >= 0 else { return nil }
        var text = [UInt16](repeating: 0, count: Int(length))
        _ = text.withUnsafeMutableBufferPointer { nt_take_lead_report(terminal, $0.baseAddress, length) }
        return String(decoding: text, as: UTF16.self)
    }

    fileprivate func exited(_ code: DWORD, generation: Int) {
        guard generation == self.generation else { return }
        // the exit thread can post before the worker's console reaches the main thread
        if launching {
            launchExit = code
            return
        }
        flush()
        exitScreen = screenText()
        log("native: program exited \(code)")
        // refused by the SSH agent before it was in: the panes still waiting would only ask that agent again
        if loginTurn != nil, let gate = loginGate?(),
           RemotePresentationConnection.refusedByAgent(exitStatus: Int32(bitPattern: code), stderr: [screenLine()]) { gate.hold() }
        passLoginTurn()
        feed(Data("\r\n\u{1b}[2m[process exited with code \(code)]\u{1b}[0m\r\n".utf8))
        if onCloseKey != nil { feed(Data("\u{1b}[2mPress any key to close.\u{1b}[0m\r\n".utf8)) }
        console?.close()
        console = nil
        onExit?(Int(Int32(bitPattern: code)))
        if let testScreen, terminal != nil {
            try? Data(screenText().utf8).write(to: URL(fileURLWithPath: testScreen))
            DestroyWindow(GetAncestor(window, UINT(GA_ROOT)))
        }
    }

    /// screenText is the visible screen, a line per row.
    func screenText() -> String {
        guard let terminal else { return "" }
        let length = nt_screen_text(terminal, nil, 0)
        var text = [UInt16](repeating: 0, count: Int(length))
        nt_screen_text(terminal, &text, length)
        return String(decoding: text, as: UTF16.self)
    }

    func move(x: Int32, y: Int32, width: Int32, height: Int32) {
        MoveWindow(window, x, y, width, height, true)
    }

    fileprivate func resize() {
        guard let terminal, let window else { return }
        var client = RECT()
        GetClientRect(window, &client)
        var columns: Int32 = 0, rows: Int32 = 0
        nt_resize(terminal, client.right - client.left, client.bottom - client.top, &columns, &rows, { context, bytes, length in
            guard let context, let bytes else { return }
            let reply = Data(bytes: bytes, count: Int(length))
            MainActor.assumeIsolated { Unmanaged<NativeTerminal>.fromOpaque(context).takeUnretainedValue().write(reply) }
        }, Unmanaged.passUnretained(self).toOpaque())
        guard (columns, rows) != grid else { return }
        grid = (columns, rows)
        console?.resize(columns: Int16(clamping: columns), rows: Int16(clamping: rows))
    }

    func setDPI(_ dpi: UInt32) {
        guard let terminal else { return }
        nt_set_dpi(terminal, dpi)
        resize()
    }

    fileprivate func dpiChanged(_ dpi: UInt32, suggested: RECT) {
        SetWindowPos(window, nil, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top,
                     UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        setDPI(dpi)
    }

    fileprivate func paint() {
        guard let terminal else { return }
        let painting = PerfCounters.now()
        nt_paint(terminal)
        PerfCounters.painted(since: painting)
    }

    fileprivate func focus(_ focused: Bool) {
        if let terminal { nt_set_focus(terminal, focused ? 1 : 0) }
        restartBlink(running: focused)
        if focused { onFocus?() }
    }

    /// restartBlink shows the cursor and starts its blink over, as libghostty does on focus and on a key. Without focus the
    /// cursor is the steady hollow block, so the timer stops.
    fileprivate func restartBlink(running: Bool = true) {
        guard let terminal else { return }
        nt_cursor_blink(terminal, 1)
        if running {
            SetTimer(window, blinkTimer, UINT(TerminalCursorConfig.blinkInterval * 1000), nil)
        } else {
            KillTimer(window, blinkTimer)
        }
    }

    /// blink steps the cursor's blink on the timer; the shim flips it only while the cursor blinks.
    fileprivate func blink() {
        if let terminal { nt_cursor_blink(terminal, 0) }
    }

    private var modifiers: TerminalInput.Modifiers {
        var modifiers: TerminalInput.Modifiers = []
        if GetKeyState(VK_SHIFT) < 0 { modifiers.insert(.shift) }
        if GetKeyState(VK_MENU) < 0 { modifiers.insert(.alt) }
        if GetKeyState(VK_CONTROL) < 0 { modifiers.insert(.control) }
        return modifiers
    }

    /// linkModifiers is whether Ctrl, alone or with Shift, is held for a link, and Shift with it. A HUD panel never has the
    /// keyboard, so its thread's key state can lag the keys; it reads the keys themselves too.
    private var linkModifiers: (held: Bool, shift: Bool) {
        let passive = passive
        let held: (Int32) -> Bool = { GetKeyState($0) < 0 || (passive && GetAsyncKeyState($0) < 0) }
        return (held(VK_CONTROL) && !held(VK_MENU), held(VK_SHIFT))
    }

    var hasSelection: Bool { terminal.map { nt_has_selection($0) != 0 } ?? false }

    /// realized is whether the emulator exists, which every read and edit of its buffer needs.
    var realized: Bool { terminal != nil }

    private var applicationCursor: Bool { terminal.map { nt_application_cursor($0) != 0 } ?? false }

    private var mouseModes: Int32 { terminal.map { nt_mouse_modes($0) } ?? 0 }

    /// reportsMouse is a program asking for the mouse; Shift keeps the mouse for selecting, as in other terminals.
    private var reportsMouse: Bool { mouseModes & 7 != 0 && GetKeyState(VK_SHIFT) >= 0 }

    /// wheel scrolls the scrollback, or reports the wheel to a program that takes the mouse, or on an alternate
    /// screen without mouse reporting (less, man) sends arrow keys.
    fileprivate func wheel(_ delta: Int16, x: Int32, y: Int32) {
        guard let terminal else { return }
        let notches = max(abs(Int32(delta)) / 120, 1)
        if reportsMouse {
            for _ in 0..<notches { report(delta > 0 ? 64 : 65, x: x, y: y, release: false) }
        } else if mouseModes & 16 != 0 {
            send(TerminalInput.wheel(up: delta > 0, notches: Int(notches), applicationCursor: applicationCursor, lines: Self.scrollLines))
        } else {
            nt_scroll(terminal, Int32(delta) * Int32(Self.scrollLines) / 120)
        }
    }

    static func openInBrowser(_ url: String) {
        ShellExecuteW(nil, Array("open".utf16) + [0], Array(url.utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }

    /// mouseDown takes button 0 left, 1 middle, 2 right at a client pixel.
    fileprivate func mouseDown(_ button: Int32, x: Int32, y: Int32) {
        guard let terminal else { return }
        if passive {
            if button == 0, linkModifiers.held, let link = link(x: x, y: y) { onLink?(link.text, linkModifiers.shift) }
            return
        }
        SetFocus(window)
        if leadCover != nil {
            onTakeLead?()
            return
        }
        if button == 0, modifiers == .control || modifiers == [.control, .shift], let link = link(x: x, y: y), link.web || onLink != nil {
            log("native: opening \(link.text)")
            if let onLink { onLink(link.text, modifiers.contains(.shift)) } else { Self.openInBrowser(link.text) }
            return
        }
        SetCapture(window)
        if reportsMouse {
            reportingButton = button
            report(button, x: x, y: y, release: false)
            return
        }
        if button == 0 {
            let time = GetMessageTime()
            let near = abs(x - clicks.x) <= GetSystemMetrics(SM_CXDOUBLECLK) && abs(y - clicks.y) <= GetSystemMetrics(SM_CYDOUBLECLK)
            let count = near && UInt32(bitPattern: time &- clicks.time) <= GetDoubleClickTime() ? clicks.count % 3 + 1 : 1
            clicks = (count, time, x, y)
            nt_select_start(terminal, x, y, Int32(count - 1))
        }
    }

    /// find selects the next match of `needle` older than the last one (newer when not `backward`), starting over from
    /// the newest line when `restart`; false when there is none.
    func find(_ needle: String, backward: Bool, restart: Bool) -> Bool {
        guard let terminal else { return false }
        if restart { lastMatch = nil }
        let found = ScrollbackSearch.find(needle, lineCount: Int(nt_line_count(terminal)), line: { line in
            let count = nt_line_runes(terminal, Int32(line), nil, 0)
            var runes = [UInt32](repeating: 0, count: Int(count))
            nt_line_runes(terminal, Int32(line), &runes, count)
            return runes
        }, after: lastMatch, backward: backward)
        lastMatch = found
        if let found { nt_select_cells(terminal, Int32(found.line), Int32(found.column), Int32(found.cells)) } else { nt_select_clear(terminal) }
        return found != nil
    }

    /// searchState counts `needle`'s matches and places the selected one among them, counted from the newest.
    func searchState(_ needle: String) -> NativeControl.SearchState? {
        guard let terminal else { return nil }
        guard !needle.isEmpty else { return NativeControl.SearchState(total: nil, selected: nil) }
        let count = ScrollbackSearch.count(needle, lineCount: Int(nt_line_count(terminal)), line: { line in
            let length = nt_line_runes(terminal, Int32(line), nil, 0)
            var runes = [UInt32](repeating: 0, count: Int(length))
            nt_line_runes(terminal, Int32(line), &runes, length)
            return runes
        }, match: lastMatch)
        return NativeControl.SearchState(total: count.total, selected: count.selected)
    }

    /// clearSearch forgets the last match and its selection, as an emptied query does.
    func clearSearch() {
        lastMatch = nil
        if let terminal { nt_select_clear(terminal) }
    }

    /// cursorColumn is the emulator's zero-based cursor column, nil before the terminal exists.
    var cursorColumn: Int? { terminal.map { Int(nt_cursor_column($0)) } }

    /// selectAll is Select All; false before the terminal exists.
    func selectAll() -> Bool {
        guard let terminal else { return false }
        nt_select_all(terminal)
        return true
    }

    /// pasteClipboard is Ctrl+V's and `session.paste`'s paste; nil while no program runs. The clipboard is read only once
    /// no copy runs, so a newer clipboard never waits under one.
    func pasteClipboard() -> NativePasteOutcome? {
        guard terminal != nil, running else { return nil }
        if pasteCopying { return .finished(Self.stillCopying) }
        guard let offer = NativePasteOffer.clipboard(owner: window) else { return .finished(nil) }
        return paste(offer)
    }

    /// insertPasted sends `text` as a paste, bracketed when the program asked for it; false while no program runs.
    @discardableResult
    func insertPasted(_ text: String) -> Bool {
        guard let terminal, running else { return false }
        send(TerminalInput.paste(text, bracketed: nt_bracketed_paste(terminal) != 0))
        return true
    }

    /// pasteText pastes `text` without the clipboard, encoded as `session.paste.text` asks; false while no program runs.
    func pasteText(_ text: String) -> Bool {
        guard let terminal, running else { return false }
        send(TerminalInput.pasteText(text, bracketed: nt_bracketed_paste(terminal) != 0))
        return true
    }

    /// link is the web address, else the path, under a client pixel; Ctrl+click opens it, over a program that takes the
    /// mouse too.
    private func link(x: Int32, y: Int32) -> (text: String, web: Bool)? {
        guard let terminal else { return nil }
        var column: Int32 = 0
        let here = nt_point_line(terminal, x, y, &column)
        return link(line: here, column: column)
    }

    /// link is the link at a cell, as `link(x:y:)` finds it; a passive terminal's OSC 8 target comes first, and a link it
    /// cut at its edge is none, as upstream #1307 keeps a HUD click to what the panel shows.
    func link(line here: Int32, column: Int32) -> (text: String, web: Bool)? {
        guard let terminal else { return nil }
        if passive, let target = hyperlink(line: here, column: column) {
            guard !hyperlinkCut(line: here, column: column, target: target) else { return nil }
            let lower = target.lowercased()
            return (target, lower.hasPrefix("https://") || lower.hasPrefix("http://"))
        }
        let lines = lineCount
        let row = TerminalLink.logical(at: Int(here), column: Int(column)) { line in
            guard line >= 0, line < lines else { return nil }
            return TerminalLink.Line(runes: runes(line: Int32(line)), wrapped: nt_line_wrapped(terminal, Int32(line)) != 0)
        }
        if passive, TerminalLink.clipped(row.text, at: row.index) { return nil }
        if let url = TerminalLink.url(in: row.text, at: row.index) { return (url, true) }
        // a HUD has no directory, so a relative path in one names nothing
        return TerminalLink.path(in: row.text, at: row.index).flatMap { !passive || Self.isRooted($0) ? ($0, false) : nil }
    }

    /// lineCount is the buffer's lines, scrollback and screen, as `runes(line:)` numbers them.
    var lineCount: Int32 { terminal.map { nt_line_count($0) } ?? 0 }

    /// runes are a buffer line's cells as `TerminalLink.row` reads them.
    func runes(line: Int32) -> [UInt32] {
        guard let terminal else { return [] }
        let count = nt_line_runes(terminal, line, nil, 0)
        var runes = [UInt32](repeating: 0, count: Int(count))
        nt_line_runes(terminal, line, &runes, count)
        return runes
    }

    /// hyperlinkEnd is the last cell of the OSC 8 run to `target` that holds `column`.
    func hyperlinkEnd(line: Int32, column: Int32, target: String) -> Int32 {
        var end = column
        while hyperlink(line: line, column: end + 1) == target { end += 1 }
        return end
    }

    /// hyperlinkCut is whether the panel cut the OSC 8 link at a cell, on its row or on a row the link wraps onto.
    private func hyperlinkCut(line: Int32, column: Int32, target: String) -> Bool {
        var line = line, begin = column, end = hyperlinkEnd(line: line, column: column, target: target)
        while begin > 0, hyperlink(line: line, column: begin - 1) == target { begin -= 1 }
        let shown: (UInt32) -> Bool = { $0 != 0 && $0 != 32 }
        while true {
            let cells = runes(line: line)
            // the cut mark can sit inside the link's own cells or right after them
            if cells.indices.contains(Int(begin)), cells[Int(begin)...min(Int(end) + 1, cells.count - 1)].contains(TerminalLink.cut) { return true }
            guard Int(end) == cells.lastIndex(where: shown), line + 1 < lineCount,
                  let next = runes(line: line + 1).firstIndex(where: shown), hyperlink(line: line + 1, column: Int32(next)) == target
            else { return false }
            line += 1
            begin = Int32(next)
            end = hyperlinkEnd(line: line, column: begin, target: target)
        }
    }

    /// hyperlink is the OSC 8 target of a cell, nil when it has none.
    func hyperlink(line: Int32, column: Int32) -> String? {
        guard let terminal, case let count = nt_line_hyperlink(terminal, line, column, nil, 0), count > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(count))
        nt_line_hyperlink(terminal, line, column, &bytes, count)
        return String(decoding: bytes, as: UTF8.self)
    }

    /// takesPointer is whether a passive terminal answers the pointer at screen `point`: only with Ctrl, alone or with
    /// Shift, held over a link.
    fileprivate func takesPointer(at point: POINT) -> Bool {
        // a right or middle press is the pane's: the hit test of a press already sees its button down
        guard linkModifiers.held, GetAsyncKeyState(VK_RBUTTON) >= 0,
              GetAsyncKeyState(VK_MBUTTON) >= 0 else { return false }
        var client = point
        ScreenToClient(window, &client)
        return link(x: client.x, y: client.y) != nil
    }

    fileprivate func mouseUp(_ button: Int32, x: Int32, y: Int32) {
        guard !passive else { return }
        ReleaseCapture()
        KillTimer(window, autoscrollTimer)
        if let held = reportingButton {
            reportingButton = nil
            report(held, x: x, y: y, release: true)
        } else if button == 0, let terminal {
            nt_select_end(terminal)
        } else if button == 2, Self.rightClickPastes, GetKeyState(VK_SHIFT) >= 0 {
            perform(.paste)
        } else if button == 2 {
            var point = POINT(x: x, y: y)
            ClientToScreen(window, &point)
            contextMenu(at: point)
        }
    }

    /// contextMenu is the terminal's menu; a program that takes the mouse gets right clicks, and Shift+right opens it.
    fileprivate func contextMenu(at point: POINT) {
        let entries = NativeMenu.terminal(hasSelection: terminal.map { nt_has_selection($0) != 0 } ?? false,
                                          canPaste: IsClipboardFormatAvailable(UINT(CF_UNICODETEXT)), shortcuts: Keys.keymap.shortcuts)
        if case .command(let command)? = showMenu(entries, owner: window, at: point) { perform(command) }
    }

    func perform(_ command: NativeMenu.Command) {
        guard let terminal else { return }
        switch command {
        case .copy: copySelection()
        case .paste: paste()
        case .selectAll: nt_select_all(terminal)
        case .clearScrollback: nt_clear_scrollback(terminal)
        case .fontBigger, .fontSmaller, .fontReset:
            let next = NativeMenu.points(after: command, from: points)
            if let onFontSize { onFontSize(next) } else { setFontSize(next) }
        default:
            if let onWindowCommand { onWindowCommand(command) } else if command == .quit { DestroyWindow(window) }
        }
    }

    fileprivate func mouseMove(x: Int32, y: Int32, leftHeld: Bool) {
        guard let terminal else { return }
        updateLinkLabel()
        guard !passive else { return }
        let modes = mouseModes
        if reportingButton != nil ? modes & 6 != 0 : modes & 4 != 0 && GetKeyState(VK_SHIFT) >= 0 {
            var column: Int32 = 0, row: Int32 = 0
            nt_cell_at(terminal, x, y, &column, &row)
            guard (column, row) != lastMotionCell else { return }
            lastMotionCell = (column, row)
            report(reportingButton ?? 3, x: x, y: y, release: false, motion: true)
        } else if leftHeld, reportingButton == nil {
            nt_select_extend(terminal, x, y)
            var client = RECT()
            GetClientRect(window, &client)
            if y < 0 || y >= client.bottom { SetTimer(window, autoscrollTimer, 50, nil) }
        }
    }

    /// autoscroll scrolls a selection dragged above or below the view, a tick at a time while the button is held there.
    fileprivate func autoscroll() {
        var point = POINT()
        var client = RECT()
        GetCursorPos(&point)
        ScreenToClient(window, &point)
        GetClientRect(window, &client)
        let lines = TerminalInput.autoscrollLines(y: Int(point.y), height: Int(client.bottom), step: Int(GetDpiForWindow(window)) / 5)
        guard let terminal, lines != 0, GetKeyState(VK_LBUTTON) < 0 else {
            KillTimer(window, autoscrollTimer)
            return
        }
        nt_scroll(terminal, Int32(lines))
        nt_select_extend(terminal, point.x, point.y)
    }

    /// pointerCursor shows the hand over a web address while Ctrl is held, since Ctrl+click opens it; nil leaves the
    /// class's I-beam.
    fileprivate func pointerCursor() -> HCURSOR? {
        guard GetKeyState(VK_CONTROL) < 0 else { return nil }
        var point = POINT()
        GetCursorPos(&point)
        ScreenToClient(window, &point)
        return link(x: point.x, y: point.y) == nil ? nil : LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32649)) // IDC_HAND
    }

    /// updateLinkLabel shows the target of the link under the pointer while Ctrl is held, as the hand cursor does, and
    /// hides it once Ctrl, the pointer or the link is gone. While shown a timer checks again, since a Ctrl released over
    /// another window or a pointer that left sends this one nothing.
    fileprivate func updateLinkLabel() {
        var label: String?
        var point = POINT()
        GetCursorPos(&point)
        let screen = point
        if GetAsyncKeyState(VK_CONTROL) < 0, WindowFromPoint(point) == window {
            ScreenToClient(window, &point)
            label = link(x: point.x, y: point.y).map { LinkHover.label(for: $0.text) { [sessionName] in sessionName?($0) } }
        }
        // a session-wide HUD can span both panes of a split: its label follows the pointer to the one under it
        let pane = passive ? (label == nil ? labelPane : paneUnder(screen)) ?? self : self
        guard label != linkLabel || (passive && label != nil && pane !== labelPane) else { return }
        linkLabel = label
        if passive {
            if let old = labelPane, old !== pane, let shown = old.terminal { nt_set_link_label(shown, nil) }
            labelPane = label == nil ? nil : pane
        }
        if let shown = pane.terminal {
            label.map { Array($0.utf16) + [0] }.withUnsafeOptionalBuffer { nt_set_link_label(shown, $0) }
        }
        if label == nil { KillTimer(window, linkLabelTimer) } else { SetTimer(window, linkLabelTimer, 200, nil) }
    }

    /// paneUnder is the pane drawn right under this HUD panel's frame at screen `point`, nil when something else is.
    fileprivate func paneUnder(_ point: POINT) -> NativeTerminal? {
        var next = GetParent(window).flatMap { GetWindow($0, UINT(GW_HWNDNEXT)) }
        while let sibling = next {
            var rect = RECT()
            if IsWindowVisible(sibling), GetWindowRect(sibling, &rect), PtInRect(&rect, point) {
                return terminals[sibling].flatMap { $0.passive ? nil : $0 }
            }
            next = GetWindow(sibling, UINT(GW_HWNDNEXT))
        }
        return nil
    }

    /// refreshCursor reapplies the cursor when Ctrl goes down or up over a still mouse.
    fileprivate func refreshCursor() {
        var point = POINT()
        GetCursorPos(&point)
        // Ctrl reaches the pane with the keyboard, so a HUD panel under the pointer is told here
        if let under = WindowFromPoint(point), under != window, let panel = terminals[under], panel.passive { return panel.refreshCursor() }
        updateLinkLabel()
        guard WindowFromPoint(point) == window else { return }
        SendMessageW(window, UINT(WM_SETCURSOR), WPARAM(UInt(bitPattern: Int(bitPattern: window))), LPARAM(HTCLIENT) | LPARAM(WM_MOUSEMOVE) << 16)
    }

    private func report(_ button: Int32, x: Int32, y: Int32, release: Bool, motion: Bool = false) {
        guard let terminal else { return }
        var column: Int32 = 0, row: Int32 = 0
        nt_cell_at(terminal, x, y, &column, &row)
        write(Data(TerminalInput.mouse(button: Int(button), column: Int(column), row: Int(row), release: release,
                                         motion: motion, modifiers: modifiers, sgr: mouseModes & 8 != 0)))
    }

    /// selection is the selected text, nil without a selection.
    var selection: String? {
        guard let terminal, hasSelection else { return nil }
        let length = nt_selection_text(terminal, nil, 0)
        var text = [UInt16](repeating: 0, count: Int(length))
        nt_selection_text(terminal, &text, length)
        return String(decoding: text, as: UTF16.self)
    }

    private func copySelection() {
        guard let terminal else { return }
        let length = nt_selection_text(terminal, nil, 0)
        var text = [UInt16](repeating: 0, count: Int(length) + 1)
        nt_selection_text(terminal, &text, length)
        nt_select_clear(terminal)
        guard length > 0 else { return }
        Self.writeClipboard(text, owner: window)
    }

    /// writeClipboard puts NUL-terminated UTF-16 `text` on the clipboard as its only content. A `concealed` text, such
    /// as a pairing code's key, is kept out of Windows' clipboard history and cloud sync.
    static func writeClipboard(_ text: [UInt16], owner: HWND?, concealed: Bool = false) {
        guard OpenClipboard(owner) else { return }
        defer { CloseClipboard() }
        EmptyClipboard()
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(text.count * 2)), let pointer = GlobalLock(memory) else { return }
        text.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(memory)
        SetClipboardData(UINT(CF_UNICODETEXT), memory)
        guard concealed else { return }
        for format in ["CanIncludeInClipboardHistory", "CanUploadToCloudClipboard"] {
            guard let flag = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(MemoryLayout<DWORD>.size)), let value = GlobalLock(flag) else { continue }
            value.storeBytes(of: DWORD(0), as: DWORD.self)
            GlobalUnlock(flag)
            SetClipboardData(RegisterClipboardFormatW(Array(format.utf16) + [0]), flag)
        }
        SetClipboardData(RegisterClipboardFormatW(Array("ExcludeClipboardContentFromMonitorProcessing".utf16) + [0]), GlobalAlloc(UINT(GMEM_MOVEABLE), 1))
    }

    private enum Shortcut {
        case command(NativeMenu.Command)
        case custom(CustomCommand)
        /// consumed is a key the keymap took without a command: a leader, or the key that abandoned one.
        case consumed

        var command: NativeMenu.Command? { if case .command(let command) = self { command } else { nil } }
    }

    /// shortcut is what a key chord does: the fixed editing chords (WindowsKeymap.reserved; Ctrl+C copies only
    /// while there is a selection), then the keymap. A window command does nothing in a window without a sidebar.
    private func shortcut(_ key: Int32, repeating: Bool) -> Shortcut? {
        guard let chord = Keys.chord(virtualKey: key) else { return nil }
        if let command = WindowsKeymap.fixedCommand(for: chord, hasSelection: hasSelection), command != .closeWindow,
           command != .settings || onWindowCommand != nil {
            return !repeating || WindowsKeymap.fixedCommandRepeats(command) ? .command(command) : .consumed
        }
        switch Keys.keymap.press(chord, repeating: repeating) {
        case .command(let command):
            // reload_page acts only on a page in front (F5 by default), and a window command only in a window with one;
            // otherwise the key stays the program's, and so do its repeats
            let reloadsNothing = command == .reloadPage && NativeApp.shell(for: GetAncestor(window, UINT(GA_ROOT)))?.pageReloadTarget == nil
            let fontCommand = [.fontBigger, .fontSmaller, .fontReset].contains(command)
            if !reloadsNothing, onWindowCommand != nil || fontCommand { return .command(command) }
            if !repeating { Keys.keymap.passedOn(chord) }
            return nil
        case .custom(let command): return .custom(command)
        case .consumed: return .consumed
        case .pass: return nil
        }
    }

    /// key sends what a non-character key types; false leaves the key to Windows (Alt+F4, Alt+Space). `count` is the
    /// message's repeat count: Windows merges a held key's repeats into one message while the window is busy (a session
    /// switch on a loaded machine). A session step takes them all in one switch, so a long hold neither loses steps nor
    /// queues switches that would go on after the key is up; any other repeating command runs once per message.
    fileprivate func key(_ key: Int32, repeating: Bool, count: Int = 1) -> Bool {
        if repeating, key == heldKey {
            dropQueuedCharacters()
            return true
        }
        heldKey = nil
        if leadCover != nil {
            if ![VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN].contains(key) { onTakeLead?() }
            return true
        }
        if !running, let onCloseKey, ![VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN].contains(key) {
            onCloseKey()
            return true
        }
        let modifiers = modifiers
        if let shortcut = shortcut(key, repeating: repeating) {
            // TranslateMessage already queued the chord's WM_CHAR (^C, ^V, ^_), which must not type
            dropQueuedCharacters()
            // the merged repeats go through the keymap as repeats: only a command that repeats steps further
            if case .command(let command) = shortcut, count > 1, let onWindowSteps {
                var steps = 1
                while steps < count, self.shortcut(key, repeating: true)?.command == command { steps += 1 }
                if steps > 1, onWindowSteps(command, steps) { return true }
            }
            run(shortcut)
            return true
        }
        // app shortcuts stay the app's; any other press in a pane whose question waits on the phone list hands it back
        if ![VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN].contains(key), onHeldKey?() == true {
            heldKey = key
            dropQueuedCharacters()
            return true
        }
        if key == VK_APPS {
            // at the mouse when it is over the terminal, else at its corner
            var point = POINT(), origin = POINT(), client = RECT()
            GetCursorPos(&point)
            GetClientRect(window, &client)
            ClientToScreen(window, &origin)
            if !(origin.x..<origin.x + client.right).contains(point.x) || !(origin.y..<origin.y + client.bottom).contains(point.y) {
                point = origin
            }
            contextMenu(at: point)
            return true
        }
        if modifiers == .shift, key == VK_PRIOR || key == VK_NEXT, let terminal {
            nt_scroll(terminal, (key == VK_PRIOR ? 1 : -1) * max(grid.rows / 2, 1))
            return true
        }
        if modifiers.contains(.alt), key == VK_F4 { return false }
        let mapped: TerminalInput.Key? = switch key {
        case VK_UP: .up
        case VK_DOWN: .down
        case VK_RIGHT: .right
        case VK_LEFT: .left
        case VK_HOME: .home
        case VK_END: .end
        case VK_INSERT: .insert
        case VK_DELETE: .delete
        case VK_PRIOR: .pageUp
        case VK_NEXT: .pageDown
        case VK_F1...VK_F12: .function(Int(key - VK_F1) + 1)
        default: nil
        }
        guard let mapped, let sequence = TerminalInput.sequence(for: mapped, modifiers: modifiers, applicationCursor: applicationCursor)
        else { return false }
        send(sequence)
        onKeystroke?(.other)
        onUserInput?(.other)
        return true
    }

    private func run(_ shortcut: Shortcut) {
        switch shortcut {
        case .command(let command): perform(command)
        case .custom(let command): NativeApp.runCustomCommand(command, from: self)
        case .consumed: break
        }
    }

    private func dropQueuedCharacters() {
        var queued = MSG()
        while PeekMessageW(&queued, window, UINT(WM_CHAR), UINT(WM_CHAR), UINT(PM_REMOVE)) {}
        while PeekMessageW(&queued, window, UINT(WM_SYSCHAR), UINT(WM_SYSCHAR), UINT(PM_REMOVE)) {}
    }

    /// releasedKey ends the hand-back key's swallow; its release is swallowed too.
    fileprivate func releasedKey(_ key: Int32) -> Bool {
        guard key == heldKey else { return false }
        heldKey = nil
        return true
    }

    fileprivate func character(_ unit: UInt16, alt: Bool) {
        // the key that takes the lead types nothing
        if leadCover != nil { return }
        // the key that closed an exited `--wait` terminal already ran onCloseKey
        if !running, onCloseKey != nil { return }
        if (0xD800..<0xDC00).contains(unit) {
            highSurrogate = unit
            return
        }
        let units = highSurrogate.map { (0xDC00..<0xE000).contains(unit) ? [$0, unit] : [unit] } ?? [unit]
        highSurrogate = nil
        let text = String(decoding: units, as: UTF16.self)
        send(TerminalInput.character(text, alt: alt))
        if let keystroke = StatusKeystroke.typed(text) {
            onKeystroke?(alt ? .other : keystroke)
            onUserInput?(alt ? .other : keystroke)
        }
    }

    // a copy reports its own failure; a refusal is told here
    private func paste() {
        if case .finished(let reason?)? = pasteClipboard() { refusePaste(reason) }
    }

    /// drop pastes the paths of files dropped from Explorer, so a shell does not run them, copied first to the host a
    /// remote pane's program runs on.
    fileprivate func drop(_ drop: HDROP) {
        // a HUD passes a drop to the pane under it, as it does a click: its HTTRANSPARENT hit test holds only for this
        // thread, so a drag from Explorer finds the panel (upstream 9da171275)
        if passive {
            var point = POINT()
            DragQueryPoint(drop, &point)
            ClientToScreen(window, &point)
            if let under = paneUnder(point) { return under.drop(drop) }
        }
        let paths = NativePasteOffer.paths(drop)
        DragFinish(drop)
        guard terminal != nil, running, !paths.isEmpty else { return }
        if case .finished(let reason?) = paste(NativePasteOffer(files: paths)) { refusePaste(reason) }
        SetForegroundWindow(GetAncestor(window, UINT(GA_ROOT)))
        SetFocus(window)
    }

    /// type sends `text` as typed keys, each line ending as Return; false while no program runs.
    func type(_ text: String) -> Bool {
        guard running else { return false }
        send(TerminalInput.paste(text, bracketed: false))
        if let keystroke = StatusKeystroke.typed(text) { onKeystroke?(keystroke) }
        return true
    }

    private func takeClipboard() -> String? {
        guard let terminal else { return nil }
        var length: Int32 = 0
        guard nt_take_clipboard(terminal, nil, 0, &length) != 0 else { return nil }
        var text = [UInt16](repeating: 0, count: Int(length) + 1)
        var took: Int32 = 0
        guard nt_take_clipboard(terminal, &text, length, &took) != 0 else { return nil }
        return String(decoding: text.prefix(Int(took)), as: UTF16.self)
    }

    private func takeNotification() -> (title: String, body: String)? {
        guard let terminal else { return nil }
        var titleLength: Int32 = 0, bodyLength: Int32 = 0
        guard nt_take_notification(terminal, nil, 0, &titleLength, nil, 0, &bodyLength) != 0 else { return nil }
        var title = [UInt16](repeating: 0, count: Int(titleLength)), body = [UInt16](repeating: 0, count: Int(bodyLength))
        var tookTitle: Int32 = 0, tookBody: Int32 = 0
        guard nt_take_notification(terminal, &title, titleLength, &tookTitle, &body, bodyLength, &tookBody) != 0 else { return nil }
        return (String(decoding: title, as: UTF16.self), String(decoding: body, as: UTF16.self))
    }

    /// title is the program's OSC 0/2 title, empty when it set none.
    var title: String { shimText(nt_title) }

    /// reportedDirectory is what the shell last reported as its working directory, raw (see SessionNaming).
    var reportedDirectory: String { shimText(nt_pwd) }

    private func shimText(_ read: (OpaquePointer?, UnsafeMutablePointer<UInt16>?, Int32) -> Int32) -> String {
        guard let terminal else { return "" }
        let length = read(terminal, nil, 0)
        var units = [UInt16](repeating: 0, count: Int(length))
        _ = read(terminal, &units, length)
        return String(decoding: units, as: UTF16.self)
    }

    /// screen is every line of the scrollback and screen, oldest first, and how many of the last ones are the screen.
    /// A never-written cell's rune is 0; it reads as a space, so blank rows and line ends trim as they do on a Mac.
    var screen: (lines: [String], rows: Int)? {
        guard let terminal else { return nil }
        let lines = (0..<nt_line_count(terminal)).map { line in
            let count = nt_line_runes(terminal, line, nil, 0)
            var runes = [UInt32](repeating: 0, count: Int(count))
            nt_line_runes(terminal, line, &runes, count)
            return String(String.UnicodeScalarView(runes.compactMap { Unicode.Scalar($0 == 0 ? 0x20 : $0) }))
        }
        return (lines, Int(grid.rows))
    }

    private func send(_ text: String) {
        if let terminal {
            nt_scroll_to_bottom(terminal)
            nt_select_clear(terminal)
        }
        write(Data(text.utf8))
    }

    func setFontSize(_ points: Float) {
        guard let terminal else { return }
        self.points = points
        nt_set_font_size(terminal, points)
        resize()
    }

    /// cellMetrics are one cell's size and the padding on each side, in pixels.
    var cellMetrics: (width: Int32, height: Int32, padding: Int32) {
        var width: Int32 = 1, height: Int32 = 1, padding: Int32 = 0
        if let terminal { nt_cell_metrics(terminal, &width, &height, &padding) }
        return (width, height, padding)
    }

    /// paint feeds `text` to the screen as a program's output would arrive; a terminal with no program uses it to draw.
    func paint(_ text: String) {
        feed(Data(text.utf8))
    }

    func setVisible(_ visible: Bool) {
        ShowWindow(window, visible ? SW_SHOW : SW_HIDE)
        if visible, let terminal { nt_show_title(terminal) }
    }

    fileprivate func destroyed() {
        console?.close()
        console = nil
        launching = false
        onLaunched = nil
        nt_destroy(terminal)
        terminal = nil
        if passive {
            nt_hud_access_drop(UnsafeMutableRawPointer(window))
            if let shown = labelPane?.terminal { nt_set_link_label(shown, nil) }
            labelPane = nil
        }
        if let window { terminals[window] = nil }
        window = nil
    }
}

extension NativeTerminal: PaneRoleMutableSurface {
    var isRealized: Bool { started }

    /// progressToken is `paneToken`, or for a terminal started without a pane identity (a scratch, an overlay) its own,
    /// so two of them never share one report.
    var progressToken: String { paneToken.isEmpty ? ownProgressToken : paneToken }

    /// teardown hides the terminal and destroys it once the message that ended it has returned; a second call, or one
    /// after its window went with a parent, does nothing.
    func teardown() {
        guard let window else { return }
        ShowWindow(window, SW_HIDE)
        DispatchQueue.main.async { if IsWindow(window) { DestroyWindow(window) } }
    }

    // a pane's title and folder are routed by the slot that holds its terminal, so a role change moves nothing here
    func promoteToPrimaryPane() {}
    func setPaneRole(_ role: SwappablePaneRole) {}
}

/// showMenu opens a dark popup of `entries` at a screen point and returns what was picked, nil when dismissed.
@MainActor
func showMenu(_ entries: [NativeMenu.Entry], owner: HWND?, at point: POINT) -> NativeMenu.Pick? {
    var menus: [HMENU] = []
    var swatches: [HBITMAP] = []
    defer {
        menus.forEach { DestroyMenu($0) }
        swatches.forEach { DeleteObject($0) }
    }
    let dark = ChromePalette.recompute(theme: TerminalAppearance.selected, sidebarTint: 0).isDark
    let swatchSize = Int32(MulDiv(12, Int32(owner.map { GetDpiForWindow($0) } ?? 96), 96))
    func build(_ entries: [NativeMenu.Entry]) -> HMENU? {
        guard let menu = CreatePopupMenu() else { return nil }
        menus.append(menu)
        for entry in entries {
            let text = Array((entry.shortcut.isEmpty ? entry.title : "\(entry.title)\t\(entry.shortcut)").utf16) + [0]
            let state = (entry.enabled ? 0 : UINT(MF_GRAYED)) | (entry.checked ? UINT(MF_CHECKED) : 0)
            if !entry.children.isEmpty, let submenu = build(entry.children) {
                menus.removeAll { $0 == submenu } // the parent menu destroys its submenus
                AppendMenuW(menu, UINT(MF_POPUP) | state, UINT_PTR(UInt(bitPattern: Int(bitPattern: submenu))), text)
            } else if let pick = entry.pick {
                AppendMenuW(menu, UINT(MF_STRING) | state, UINT_PTR(pick.id), text)
                if let swatch = entry.swatch, let bitmap = swatchBitmap(swatch.rgb(dark: dark), size: swatchSize) {
                    swatches.append(bitmap)
                    var item = MENUITEMINFOW()
                    item.cbSize = UINT(MemoryLayout<MENUITEMINFOW>.size)
                    item.fMask = UINT(MIIM_BITMAP)
                    item.hbmpItem = bitmap
                    SetMenuItemInfoW(menu, UINT(pick.id), false, &item)
                }
            } else if entry.children.isEmpty, entry.title.isEmpty {
                AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil)
            } else {
                AppendMenuW(menu, UINT(MF_STRING) | UINT(MF_GRAYED), 0, text)
            }
        }
        return menu
    }
    guard let menu = build(entries) else { return nil }
    return NativeMenu.Pick(id: Int(nt_track_menu(UnsafeMutableRawPointer(menu), UnsafeMutableRawPointer(owner), point.x, point.y)))
}

/// swatchBitmap is a filled circle in `rgb` on a clear ground, as the premultiplied 32-bit DIB a menu draws with alpha.
private func swatchBitmap(_ rgb: UInt32, size: Int32) -> HBITMAP? {
    var info = BITMAPINFO()
    info.bmiHeader.biSize = DWORD(MemoryLayout<BITMAPINFOHEADER>.size)
    info.bmiHeader.biWidth = size
    info.bmiHeader.biHeight = -size
    info.bmiHeader.biPlanes = 1
    info.bmiHeader.biBitCount = 32
    info.bmiHeader.biCompression = DWORD(BI_RGB)
    var bits: UnsafeMutableRawPointer?
    guard let bitmap = CreateDIBSection(nil, &info, UINT(DIB_RGB_COLORS), &bits, nil, 0), let bits else { return nil }
    let side = Int(size), pixels = bits.bindMemory(to: UInt32.self, capacity: side * side)
    let center = Double(size) / 2, radius = center - 1
    for y in 0..<side {
        for x in 0..<side {
            let dx = Double(x) + 0.5 - center, dy = Double(y) + 0.5 - center
            let alpha = UInt32(max(0, min(1, radius - (dx * dx + dy * dy).squareRoot() + 0.5)) * 255)
            let channel = { (shift: UInt32) in (rgb >> shift & 0xFF) * alpha / 255 }
            pixels[y * side + x] = alpha << 24 | channel(16) << 16 | channel(8) << 8 | channel(0)
        }
    }
    return bitmap
}

private let nativeWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        guard let window, let native = terminals[window] else { return DefWindowProcW(window, message, wParam, lParam) }
        let x = Int32(Int16(truncatingIfNeeded: lParam)), y = Int32(Int16(truncatingIfNeeded: lParam >> 16))
        switch message {
        case UINT(WM_SIZE):
            native.resize()
            return 0
        case UINT(WM_PAINT):
            native.paint()
            return 0
        case UINT(WM_ERASEBKGND):
            return 1
        case UINT(WM_DPICHANGED):
            if let suggested = UnsafePointer<RECT>(bitPattern: UInt(lParam)) {
                native.dpiChanged(UInt32(wParam >> 16 & 0xFFFF), suggested: suggested.pointee)
            }
            return 0
        case UINT(WM_SETFOCUS), UINT(WM_KILLFOCUS):
            native.focus(message == UINT(WM_SETFOCUS))
            return 0
        case UINT(WM_MOUSEWHEEL) where native.passive:
            // the wheel is the pane's, even over a link Ctrl made the HUD's
            if let pane = native.paneUnder(POINT(x: x, y: y)) { return SendMessageW(pane.window, message, wParam, lParam) }
            return 0
        case UINT(WM_MOUSEWHEEL):
            var point = POINT(x: x, y: y)
            ScreenToClient(window, &point)
            native.wheel(Int16(truncatingIfNeeded: wParam >> 16), x: point.x, y: point.y)
            return 0
        case UINT(WM_LBUTTONDOWN), UINT(WM_MBUTTONDOWN), UINT(WM_RBUTTONDOWN):
            native.mouseDown(message == UINT(WM_LBUTTONDOWN) ? 0 : message == UINT(WM_MBUTTONDOWN) ? 1 : 2, x: x, y: y)
            return 0
        case UINT(WM_LBUTTONUP), UINT(WM_MBUTTONUP), UINT(WM_RBUTTONUP):
            native.mouseUp(message == UINT(WM_LBUTTONUP) ? 0 : message == UINT(WM_MBUTTONUP) ? 1 : 2, x: x, y: y)
            return 0
        case UINT(WM_MOUSEMOVE):
            native.mouseMove(x: x, y: y, leftHeld: wParam & WPARAM(MK_LBUTTON) != 0)
            return 0
        case UINT(WM_DROPFILES):
            if let drop = HDROP(bitPattern: UInt(wParam)) { native.drop(drop) }
            return 0
        case UINT(WM_NCHITTEST) where native.passive:
            return native.takesPointer(at: POINT(x: x, y: y)) ? LRESULT(HTCLIENT) : -1 // HTTRANSPARENT
        case UINT(WM_MOUSEACTIVATE) where native.passive:
            return LRESULT(MA_NOACTIVATE)
        case UINT(WM_MOUSEACTIVATE):
            // a click into the text that activates the window keeps the keyboard in this terminal (cameToFront)
            if Int32(truncatingIfNeeded: lParam & 0xFFFF) == HTCLIENT,
               let shell = NativeApp.shell(for: GetAncestor(window, UINT(GA_ROOT))) {
                shell.terminalClickAt = GetTickCount64()
            }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_GETOBJECT) where native.passive:
            let answer = nt_hud_access_object(UnsafeMutableRawPointer(window), UInt(wParam), Int(lParam))
            return answer != 0 ? LRESULT(answer) : DefWindowProcW(window, message, wParam, lParam)
        case UINT(NT_HUD_INVOKE) where native.passive:
            native.invokeAccessLink(Int32(truncatingIfNeeded: wParam), generation: Int64(lParam))
            return 0
        case UINT(WM_NCHITTEST):
            if let parent = GetParent(window), SendMessageW(parent, UINT(NT_DIVIDER_HIT), 0, lParam) != 0 { return -1 } // HTTRANSPARENT
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_SETCURSOR):
            if lParam & 0xFFFF == LPARAM(HTCLIENT), let hand = native.pointerCursor() {
                SetCursor(hand)
                return 1
            }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_TIMER) where wParam == native.autoscrollTimer:
            native.autoscroll()
            return 0
        case UINT(WM_TIMER) where wParam == native.blinkTimer:
            native.blink()
            return 0
        case UINT(WM_TIMER) where wParam == native.linkLabelTimer:
            native.updateLinkLabel()
            return 0
        case UINT(WM_KEYUP), UINT(WM_SYSKEYUP):
            if wParam == WPARAM(VK_CONTROL) { native.refreshCursor() }
            return native.releasedKey(Int32(truncatingIfNeeded: wParam)) ? 0 : DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_KEYDOWN), UINT(WM_SYSKEYDOWN):
            if wParam == WPARAM(VK_CONTROL) { native.refreshCursor() }
            native.restartBlink()
            native.perfKeyPressed(wParam)
            let repeating = lParam & (1 << 30) != 0
            // a window that falls behind a held key gets its repeats merged into one message, counted in the low word
            let count = max(Int(lParam & 0xFFFF), 1)
            return native.key(Int32(truncatingIfNeeded: wParam), repeating: repeating, count: count) ? 0
                : DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_CHAR):
            native.character(UInt16(truncatingIfNeeded: wParam), alt: false)
            return 0
        case UINT(WM_SYSCHAR):
            guard wParam != WPARAM(UInt8(ascii: " ")) else { return DefWindowProcW(window, message, wParam, lParam) }
            native.character(UInt16(truncatingIfNeeded: wParam), alt: true)
            return 0
        case nativeOutputMessage:
            native.flush()
            return 0
        case nativeExitMessage:
            native.exited(DWORD(truncatingIfNeeded: wParam), generation: Int(lParam))
            return 0
        case UINT(WM_DESTROY):
            native.destroyed()
            // a child terminal's shell owns quitting
            if GetParent(window) == nil { PostQuitMessage(0) }
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}

private extension Optional where Wrapped == [UInt16] {
    func withUnsafeOptionalBuffer<Result>(_ body: (UnsafePointer<UInt16>?) -> Result) -> Result {
        guard let self else { return body(nil) }
        return self.withUnsafeBufferPointer { body($0.baseAddress) }
    }
}
