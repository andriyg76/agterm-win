import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// WebOverlayPage is the WebView2 `OverlayPage`, a Mac's HtmlOverlayPage: the document, the scripts agterm runs in it, the
/// files it is served from its own origin and the messages it posts back.
@MainActor
final class WebOverlayPage: OverlayPage {
    private var page: UnsafeMutableRawPointer?
    /// host is the frame's window, the page's parent and the owner of the questions it asks.
    private let host: HWND?
    let usesSavedStore: Bool
    /// textPage is the text page drawn in this document, nil for any other page.
    weak var textPage: TextPageController?
    var textSteps: (any TextPageSteps)? { textPage }
    /// onMessage takes each `chrome.webview.postMessage` JSON from the top document but `PageEscapeKeys.message`.
    var onMessage: ((String) -> Void)?
    /// fileDrop takes an `--accept-files` page's drops and pastes; its messages never reach `onMessage`.
    var fileDrop: PageFileDrop?
    /// onEscape takes an Esc or Ctrl+. a viewer page left unhandled (PageEscapeKeys).
    var onEscape: (() -> Void)?
    /// onReload takes F5 or Ctrl+R pressed in the page (`PageEscapeKeys.reloadMessage`).
    var onReload: (() -> Void)?
    /// onFailureReload takes the failure card's Reload (`showFailure`).
    var onFailureReload: (() -> Void)?
    /// textFailure is why a text or markdown page's controller could not read its file, nil once it reads it: the page
    /// reads failed meanwhile, and a Reload may still show the file (NativeTextPage.failure)
    var textFailure: String?
    /// onFind takes Ctrl+F pressed in the page (`PageEscapeKeys.findMessage`).
    var onFind: (() -> Void)?
    private var findInPage = false
    /// onChord takes a chord pressed in the page outside its fields (`PageShortcutKeys`).
    var onChord: ((Chord) -> Void)?
    /// onCtrlTab takes a Ctrl-Tab for the session switcher, true with Shift: one agterm took from the page, or one a
    /// page that borrows the key left unused (upstream #1520).
    var onCtrlTab: ((Bool) -> Void)?
    /// onZoom takes a zoom the user made in the page with Ctrl+wheel or Ctrl+plus, minus or 0 (`nt_page_zoom`).
    var onZoom: ((Double) -> Void)?
    private var serve: ((String) async -> (mime: String, data: Data)?)?
    private var servedPage: Foundation.UUID?
    private var servesLocalFile = false
    private var pending: [Int64: CheckedContinuation<String?, Never>] = [:]
    // the executions `execute(_:within:)` gave up on, until their callers see it
    private var timedOut: Set<Int64> = []
    private var nextToken: Int64 = 1
    /// generated is the file a generated document was written to, removed with the next one and with the page.
    private var generated: URL?
    /// styled is whether the page wears the theme as its look (`HtmlSource.themed`); theme is what it wears now.
    private let styled: Bool
    private var theme: HtmlOverlayTheme?
    /// overlay is what the page was opened with, which bounds where its links may go (HtmlNavigationPolicy).
    private let overlay: HtmlOverlay
    /// prompting and promptsSilenced are the Mac's: one question at a time, and none after the user declined one.
    private var prompting = false
    private var promptsSilenced = false
    /// number names the page in the log, which never carries its address; reported is the state the log last gave.
    private let number: Int
    private var reported = HtmlLoadState.loading
    private static var opened = 0

    /// startLimit is how long a page's browser may take to start before the page fails (`nt_page_start_limit`). A cold
    /// start on a loaded Azure VM took 6 to 10 s, so the limit stays well above that: only a browser that never answers
    /// reaches it, never a slow site, whose loading the limit does not cover.
    static let startLimit = TestHooks.deadline(30)
    private static let startConfigured: Void = {
        let limit = UInt32(startLimit * 1000)
        nt_page_start_limit(limit, TestHooks.enabled(.pageBrowserLate) ? 2 * limit : 0)
        if TestHooks.enabled(.pageBrowserLate), let release = ProcessInfo.processInfo.environment["AGTERM_WIN_TEST_BROWSER_RELEASE"] {
            nt_page_late_release(nullTerminatedUTF16(release))
        }
    }()

    /// prewarm starts the browser the pages with `dataFolder` use, so the first page of a server window, whose host
    /// is often still booting then, does not wait out a cold browser start beside it (#994).
    static func prewarm(dataFolder: URL) {
        nullTerminatedUTF16(dataFolder.path).withUnsafeBufferPointer { nt_page_prewarm($0.baseAddress) }
    }

    private static func nullTerminatedUTF16(_ text: String) -> [UInt16] {
        var wide = Array(text.utf16)
        wide.append(0)
        return wide
    }

    init(host: HWND?, dataFolder: URL, overlay: HtmlOverlay, usesSavedStore: Bool) {
        self.host = host
        self.overlay = overlay
        self.usesSavedStore = usesSavedStore
        styled = overlay.source.themed(linked: overlay.replicaOf != nil)
        Self.opened += 1
        number = Self.opened
        guard let host else { return }
        _ = Self.startConfigured
        log("native page \(number): loading")
        // a page with its own document or a site's gets a browser of its own, so no other page reads its cookies or
        // storage; agterm's own viewers share one
        let mode: Int32
        switch overlay.source {
        case _ where usesSavedStore: mode = NT_PAGE_SAVED
        case .file, .url, .document, .replica: mode = NT_PAGE_ISOLATED
        case .image, .markdown, .text, .pdf, .files, .unreadable, .review: mode = NT_PAGE_SHARED
        }
        page = Self.nullTerminatedUTF16(dataFolder.path).withUnsafeBufferPointer {
            nt_page_create(UnsafeMutableRawPointer(host), $0.baseAddress, mode)
        }
    }

    /// applyTheme gives later documents `theme`, as a Mac's HtmlOverlayPage.applyTheme does; true when the page wears
    /// it as its look and so should show its document again. Nothing runs in the live document.
    @discardableResult
    func applyTheme(_ theme: HtmlOverlayTheme) -> Bool {
        guard let page, theme != self.theme else { return false }
        let first = self.theme == nil
        // a changed sidebar tint alone reaches the document at its next load, keeping what the user typed (upstream #1501)
        let reloads = !(self.theme.map { theme.hasSameTerminalColors(as: $0) } ?? false)
        self.theme = theme
        let canvas = styled ? UInt32(theme.background.dropFirst(), radix: 16) ?? UInt32.max : UInt32.max
        Self.nullTerminatedUTF16(PageTheme.script(theme, styled: styled) + ";\n" + PageShortcutKeys.script).withUnsafeBufferPointer {
            nt_page_theme(page, $0.baseAddress, canvas)
        }
        return styled && !first && reloads
    }


    func move(x: Int32, y: Int32, width: Int32, height: Int32) {
        if let page { nt_page_move(page, x, y, width, height) }
    }

    func focus() {
        if let page { nt_page_focus(page) }
    }

    /// keysOff is upstream #1176's failed page: while the page's model reads failed, the app's chords work over it, a
    /// bare Esc or Ctrl+. closes it as `PageEscapeKeys`, and its document under the error gets no keys.
    func keysOff(_ off: Bool) {
        if let page { nt_page_keys_off(page, off ? 1 : 0) }
    }


    var holdsFocus: Bool { webFocused }

    // WebView2 draws whether shown or not, and a log page follows its file through TextPageController.onScreen
    func setOnScreen(_ onScreen: Bool) {}

    func setZoom(_ zoom: Double) {
        if let page { nt_page_zoom(page, zoom) }
    }

    static func zoom(_ json: String) -> Double? {
        let prefix = #"{"agtermPageZoom":"#
        guard json.hasPrefix(prefix), json.hasSuffix("}") else { return nil }
        return Double(json.dropFirst(prefix.count).dropLast())
    }

    /// focusSearch hands the page the keys and puts them in its Find, which a text page's and a markdown page's script draw.
    func focusSearch() {
        guard !findInPage else { return }
        focus()
        if let page { nt_page_focus_find(page) }
    }

    private var shown: Bool { host.map { IsWindowVisible($0) } ?? false }

    func load(file path: String) {
        guard let page else { return }
        serveOrigin(nil)
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        Self.nullTerminatedUTF16(normalized).withUnsafeBufferPointer {
            nt_page_navigate_file(page, $0.baseAddress)
        }
    }

    func load(url: URL) {
        guard let page else { return }
        serveOrigin(nil)
        Self.nullTerminatedUTF16(url.absoluteString).withUnsafeBufferPointer {
            nt_page_navigate_url(page, $0.baseAddress)
        }
    }

    func load(html: String) {
        guard let page else { return }
        serveOrigin(nil)
        Self.nullTerminatedUTF16(html).withUnsafeBufferPointer { nt_page_navigate_html(page, $0.baseAddress) }
    }

    /// load(page:path:serve:) loads HTML file page `id` from its own origin (HtmlPageAddress), where `serve` answers each
    /// file it asks for, the page's own included.
    /// `scripts` false runs none of the file's own scripts (no --js), as on a Mac.
    func load(page id: Foundation.UUID, path: String, local: Bool, scripts: Bool,
              serve: @escaping (String) async -> (mime: String, data: Data)?) {
        guard let page, let url = HtmlPageAddress.url(page: id, path: path) else { return }
        nt_page_served_scripts(page, scripts ? 1 : 0)
        serveOrigin(url.host)
        self.serve = serve
        servedPage = id
        servesLocalFile = local
        Self.nullTerminatedUTF16(url.absoluteString).withUnsafeBufferPointer { nt_page_navigate_url(page, $0.baseAddress) }
    }

    /// loadLocked shows the document `serve` answers at https://`host`/ in a locked page (`nt_page_lock`): nothing loads
    /// but that origin and data:, the page goes nowhere else, and only its own messages arrive. The document's own scripts
    /// never run; `configure`'s do.
    func loadLocked(host: String, serve: @escaping (String) async -> (mime: String, data: Data)?) {
        guard let page else { return }
        nt_page_served_scripts(page, 0)
        nt_page_lock(page, 1)
        serveOrigin(host)
        self.serve = serve
        Self.nullTerminatedUTF16("https://\(host)/").withUnsafeBufferPointer { nt_page_navigate_url(page, $0.baseAddress) }
    }

    /// post sends `json` to the document as a `chrome.webview` message; false when it could not be sent.
    @discardableResult
    func post(_ json: String) -> Bool {
        guard let page else { return false }
        return Self.nullTerminatedUTF16(json).withUnsafeBufferPointer { nt_page_post(page, $0.baseAddress) } != 0
    }

    private func serveOrigin(_ host: String?) {
        guard let page else { return }
        serve = nil
        servedPage = nil
        if let host {
            Self.nullTerminatedUTF16(host).withUnsafeBufferPointer { nt_page_serve_host(page, $0.baseAddress) }
        } else {
            nt_page_serve_host(page, nil)
        }
    }

    private func respond(_ resource: Int64, to address: String) {
        guard let serve else { return reply(resource, nil) }
        Task { @MainActor [weak self] in
            let body = await serve(address)
            self?.reply(resource, body)
        }
    }

    private func reply(_ resource: Int64, _ body: (mime: String, data: Data)?) {
        guard let page else { return }
        let data = body?.data ?? Data()
        Self.nullTerminatedUTF16(body?.mime ?? "").withUnsafeBufferPointer { mime in
            data.withUnsafeBytes { bytes in
                nt_page_respond(page, resource, body == nil ? 404 : 200, mime.baseAddress,
                                bytes.bindMemory(to: UInt8.self).baseAddress, Int32(data.count))
            }
        }
    }

    /// load(document:) shows HTML the app generated. It goes through a file because NavigateToString stops at 2 MB,
    /// under a text page's budget.
    func load(document html: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(Self.generatedFolder, isDirectory: true)
            .appendingPathComponent(UUID().uuidString + ".html")
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(html.utf8).write(to: file, options: .atomic)
        } catch {
            load(html: html)
            return
        }
        removeGenerated()
        generated = file
        load(file: file.path)
    }

    /// configure sets what every later navigation gets: `scripts` run once the DOM is parsed, whatever the document's
    /// CSP, but their listeners only while `pageScripts`; `blockNetwork` refuses every request but the document.
    func configure(scripts: String?, pageScripts: Bool, blockNetwork: Bool) {
        guard let page else { return }
        if let scripts {
            Self.nullTerminatedUTF16(scripts).withUnsafeBufferPointer {
                nt_page_configure(page, $0.baseAddress, pageScripts ? 1 : 0, blockNetwork ? 1 : 0)
            }
        } else {
            nt_page_configure(page, nil, pageScripts ? 1 : 0, blockNetwork ? 1 : 0)
        }
    }

    /// setStartScript sets the script every later document runs at creation, before its own; it needs page scripts.
    func setStartScript(_ script: String?) {
        guard let page else { return }
        if let script {
            Self.nullTerminatedUTF16(script).withUnsafeBufferPointer { nt_page_start_script(page, $0.baseAddress) }
        } else {
            nt_page_start_script(page, nil)
        }
    }

    /// execute runs `script` in the top document and returns its result as JSON, or nil when it threw or the page went.
    func execute(_ script: String) async -> String? {
        guard let page else { return nil }
        let token = nextToken
        nextToken += 1
        return await withCheckedContinuation { continuation in
            pending[token] = continuation
            Self.nullTerminatedUTF16(script).withUnsafeBufferPointer { nt_page_execute(page, $0.baseAddress, token) }
        }
    }

    /// execute(_:within:) is `execute` given up on after `deadline`: nil when the page did not answer in time, the
    /// reply otherwise. The wait is dropped, so a page that never answers keeps nothing pending.
    func execute(_ script: String, within deadline: Duration) async -> String?? {
        guard let page else { return .some(nil) }
        let token = nextToken
        nextToken += 1
        let reply: String? = await withCheckedContinuation { continuation in
            pending[token] = continuation
            Self.nullTerminatedUTF16(script).withUnsafeBufferPointer { nt_page_execute(page, $0.baseAddress, token) }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: deadline)
                guard let self, let continuation = pending.removeValue(forKey: token) else { return }
                timedOut.insert(token)
                continuation.resume(returning: nil)
            }
        }
        return timedOut.remove(token) != nil ? nil : .some(reply)
    }

    /// webFocused is whether the page's document holds the keyboard and takes keys.
    var webFocused: Bool { page.map { nt_page_web_focused($0) != 0 } ?? false }

    /// devtools calls DevTools protocol `method` with the JSON `params`, given up on after `deadline` as `execute` is.
    func devtools(_ method: String, params: String, within deadline: Duration) async -> String?? {
        guard let page else { return .some(nil) }
        let token = nextToken
        nextToken += 1
        let reply: String? = await withCheckedContinuation { continuation in
            pending[token] = continuation
            Self.nullTerminatedUTF16(method).withUnsafeBufferPointer { name in
                Self.nullTerminatedUTF16(params).withUnsafeBufferPointer { nt_page_devtools(page, name.baseAddress, $0.baseAddress, token) }
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: deadline)
                guard let self, let continuation = pending.removeValue(forKey: token) else { return }
                timedOut.insert(token)
                continuation.resume(returning: nil)
            }
        }
        return timedOut.remove(token) != nil ? nil : .some(reply)
    }

    /// drain hands out what the page queued since the last NT_PAGE_STATE.
    func drain() {
        guard let page else { return }
        reportState(page)
        var buffer = [UInt16](repeating: 0, count: 4096)
        while true {
            var token: Int64 = 0
            let length = nt_page_take_message(page, &token, &buffer, Int32(buffer.count))
            if length < 0 { return }
            if Int(length) >= buffer.count {
                buffer = [UInt16](repeating: 0, count: Int(length) + 1)
                continue
            }
            let json = String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
            if token == 0, json == PageEscapeKeys.message {
                onEscape?()
            } else if token == 0, json == PageEscapeKeys.reloadMessage {
                onReload?()
            } else if token == 0, json == Self.failureReloadMessage {
                onFailureReload?()
            } else if token == 0, json == PageEscapeKeys.findMessage {
                // the shim already focused the page's Find; a second focus here would select what was typed since
                findInPage = true
                onFind?()
                findInPage = false
            } else if token == Self.ctrlTabToken {
                onCtrlTab?(json == "true")
            } else if token == 0, let reverse = PageShortcutKeys.ctrlTab(fromMessage: json) {
                // a page's own script can post this message: only a press the browser saw runs
                if nt_page_took_key(page, VK_TAB, reverse ? 5 : 1) != 0 { onCtrlTab?(reverse) }
            } else if token == 0, let press = PageShortcutKeys.press(fromMessage: json) {
                // a page's own script can post this message: only a chord the browser saw pressed runs
                if nt_page_took_key(page, press.key, press.mods) != 0 { onChord?(press.chord) }
            } else if token == 0, let zoom = Self.zoom(json) {
                onZoom?(zoom)
            } else if token == 0 {
                if fileDrop?.take(json) != true { onMessage?(json) }
            } else if token == PageNewWindow.token {
                newWindow(json)
            } else if token < 0 {
                respond(-token, to: json)
            } else if let continuation = pending.removeValue(forKey: token) {
                continuation.resume(returning: json == "null" ? nil : json)
            }
        }
    }

    /// newWindow decides a window the page asked for, which the shim never opens itself (#600).
    private func newWindow(_ json: String) {
        guard let request = PageNewWindow.parse(json) else { return }
        let decision = request.decision(for: overlay)
        log("page overlay: new window to \(HtmlSource.origin(of: request.url) ?? request.url.scheme ?? "?") "
            + "(user: \(request.userActivated)): \(decision)")
        guard decision == .openExternal, shown, !prompting, !promptsSilenced else { return }
        prompting = true
        AppDialogs.present(request.prompt, owner: host) { [weak self] answer in
            guard let self else { return }
            prompting = false
            if answer.buttonID == PageNewWindow.open {
                NativeTerminal.openInBrowser(request.url.absoluteString)
            } else {
                promptsSilenced = true
            }
        }
    }

    private func removeGenerated() {
        if let generated { try? FileManager.default.removeItem(at: generated) }
        generated = nil
    }

    /// address is what the page shows now, nil before it shows anything or while it shows a document the app
    /// generated, which stands for its source (HtmlPageLocation). A local file page's origin reads as its file; a server's
    /// file has no address on this machine.
    func address() -> URL? {
        documentSource().flatMap(address(of:))
    }

    /// address(of:) is `address()` for a document address `text` the page reported, as a page read's script does.
    func address(of text: String) -> URL? {
        if let servedPage, let path = HtmlPageAddress.path(of: text, page: servedPage) {
            return servesLocalFile ? URL(fileURLWithPath: WirePath.local(windows: path)) : nil
        }
        guard let url = URL(string: text) else { return nil }
        return Self.isGenerated(url) ? nil : url
    }

    /// isGenerated is true for any document written to the generated folder, not only the latest: a regenerated page
    /// (a theme change, a reload) still shows the one before it until its navigation commits (#730).
    static func isGenerated(_ url: URL) -> Bool {
        url.isFileURL && url.deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare(generatedFolder) == .orderedSame
    }

    /// generatedFolder is the temporary folder `load(document:)` writes its documents to.
    static let generatedFolder = "agterm-pages"

    /// history is where the page's history can go.
    var history: (back: Bool, forward: Bool) {
        let bits = page.map { nt_page_history($0) } ?? 0
        return (bits & 1 != 0, bits & 2 != 0)
    }

    /// go steps the history back or forward; false when there is nowhere to go.
    func go(back: Bool) -> Bool {
        guard let page else { return false }
        return nt_page_go(page, back ? -1 : 1) != 0
    }

    /// reload reloads the page shown, as a browser's Reload does.
    func reload() {
        if let page { nt_page_reload(page) }
    }

    /// reportState logs each change of the page's state once, and a failure's reason; the first load says how long the
    /// browser took to start, the figure the start limit is weighed against.
    private func reportState(_ page: UnsafeMutableRawPointer) {
        let state = loadState()
        guard state != reported else { return }
        reported = state
        switch state {
        case .loading: log("native page \(number): loading")
        case .loaded: log("native page \(number): loaded, browser started in \(nt_page_start_took(page)) ms")
        case .failed: log(.warn, "native page \(number): failed: \(loadError() ?? "no reason given")")
        }
    }

    static let failureReloadMessage = #"{"agtermPageFailureReload":true}"#
    /// ctrlTabToken marks a Ctrl-Tab the shim took from the page, the shim's kCtrlTabToken.
    static let ctrlTabToken = Int64.max - 1

    /// lendCtrlTab gives the page Ctrl-Tab before the session switcher, a `--ctrl-tab` page's (upstream #1520).
    func lendCtrlTab(_ lend: Bool) {
        if let page { nt_page_lend_ctrl_tab(page, lend ? 1 : 0) }
    }

    /// showFailure is upstream's HtmlOverlayView.failure: a failed page that shows no document gets a card with `error` and
    /// a Reload, in the page's theme, so a failed load never reads as a blank one; nil takes it down.
    func showFailure(_ error: String?) {
        guard let page else { return }
        guard let error else { return nt_page_failure_card(page, nil, nil, nil, 0, 0) }
        let look = Self.failureCard(error, theme: theme ?? PageTheme.theme(NativeTerminal.theme))
        let title = Self.nullTerminatedUTF16(look.title), detail = Self.nullTerminatedUTF16(look.detail),
            button = Self.nullTerminatedUTF16(look.button)
        title.withUnsafeBufferPointer { title in
            detail.withUnsafeBufferPointer { detail in
                button.withUnsafeBufferPointer { button in
                    nt_page_failure_card(page, title.baseAddress, detail.baseAddress, button.baseAddress, look.foreground, look.background)
                }
            }
        }
    }

    /// failureCard is what the failure card says for `error`, and its colors in `theme`, whichever renderer shows it.
    static func failureCard(_ error: String, theme: HtmlOverlayTheme)
        -> (title: String, detail: String, button: String, foreground: UInt32, background: UInt32) {
        let color = { (hex: String, fallback: UInt32) in UInt32(hex.dropFirst(), radix: 16) ?? fallback }
        return ("The page could not be loaded", error.prefix(1).uppercased() + error.dropFirst(), L10n.t("page.button.reload"),
                color(theme.foreground, theme.dark ? 0xFFFFFF : 0x1A1A1A), color(theme.background, theme.dark ? 0x1E1E1E : 0xFFFFFF))
    }

    func loadState() -> HtmlLoadState {
        guard let page, textFailure == nil else { return .failed }
        switch nt_page_state(page) {
        case 1: return .loaded
        case 0: return .loading
        default: return .failed
        }
    }

    /// documentTitle is nil for a generated document without a <title> of its own, for which WebView2 reports the
    /// generated file's name; a remote --html document keeps its own.
    func documentTitle() -> String? {
        guard let page, nt_page_state(page) == 1, let title = Self.text(page, nt_page_title) else { return nil }
        guard let source = documentSource(), let url = URL(string: source), Self.isGenerated(url) else { return title }
        return title == url.lastPathComponent || title == source ? nil : title
    }

    /// documentSource is the address of the document shown now, which a navigation the page started changes.
    /// servedPath is the file the page shows from its own origin, nil while it shows anything else.
    func servedPath() -> String? {
        guard let servedPage, let text = documentSource() else { return nil }
        return HtmlPageAddress.path(of: text, page: servedPage)
    }

    func documentSource() -> String? {
        guard let page else { return nil }
        return Self.text(page, nt_page_source)
    }

    func loadError() -> String? {
        guard let page else { return "the page view could not be created" }
        if let textFailure { return textFailure }
        guard nt_page_state(page) == 2 else { return nil }
        return Self.text(page, nt_page_error)
    }

    private static func text(_ page: UnsafeMutableRawPointer,
                             _ read: (UnsafeMutableRawPointer?, UnsafeMutablePointer<UInt16>?, Int32) -> Int32) -> String? {
        var buffer = [UInt16](repeating: 0, count: 512)
        var length = read(page, &buffer, Int32(buffer.count))
        if length >= buffer.count {
            buffer = [UInt16](repeating: 0, count: Int(length) + 1)
            length = read(page, &buffer, Int32(buffer.count))
        }
        guard length > 0, length < buffer.count else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
    }

    func close() {
        fileDrop?.close()
        fileDrop = nil
        for continuation in pending.values { continuation.resume(returning: nil) }
        pending = [:]
        onMessage = nil
        onEscape = nil
        onReload = nil
        onFailureReload = nil
        onFind = nil
        onChord = nil
        onCtrlTab = nil
        onZoom = nil
        removeGenerated()
        if let page { nt_page_destroy(page) }
        page = nil
    }
}
