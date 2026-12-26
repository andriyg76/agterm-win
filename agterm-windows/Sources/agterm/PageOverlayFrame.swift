import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

private nonisolated(unsafe) var pageFrames: [HWND: PageOverlayFrame] = [:]

/// PageOverlayFrame hosts a WebView2 page over a session, in the same overlay rectangle as a program overlay, under the
/// strip it paints itself (PageStrip) unless the page is chromeless.
@MainActor
final class PageOverlayFrame {
    private(set) var window: HWND?
    private var page: UnsafeMutableRawPointer?
    /// usesSavedStore is true for a page on the saved profile that `browser.clear` empties, as on a Mac.
    let usesSavedStore: Bool
    static var savedStorePages: Int { pageFrames.values.filter(\.usesSavedStore).count }
    private let tooltip: UnsafeMutableRawPointer?
    private let onClose: () -> Void
    /// onHide hides the page from its strip's Hide, with the page's own scope.
    var onHide: (() -> Void)?
    /// onNavigate takes the strip's other buttons: history, Reload, Open in Browser, Show in Explorer and Copy Link.
    var onNavigate: ((PageStrip.Button) -> Void)?
    /// onMessage takes each `chrome.webview.postMessage` JSON from the top document but `PageEscapeKeys.message`.
    var onMessage: ((String) -> Void)?
    /// fileDrop takes an `--accept-files` page's drops and pastes; its messages never reach `onMessage`.
    var fileDrop: PageFileDrop?
    /// onEscape takes an Esc or Ctrl+. a viewer page left unhandled (PageEscapeKeys).
    var onEscape: (() -> Void)?
    /// onReload takes F5 or Ctrl+R pressed in the page (`PageEscapeKeys.reloadMessage`).
    var onReload: (() -> Void)?
    /// onChord takes a chord pressed in the page outside its fields (`PageShortcutKeys`).
    var onChord: ((Chord) -> Void)?
    /// serve answers the requests of a page loaded with load(page:path:serve:): the file's MIME type and bytes, nil to refuse.
    private var serve: ((String) async -> (mime: String, data: Data)?)?
    private var servedPage: Foundation.UUID?
    private var servesLocalFile = false
    private var pending: [Int64: CheckedContinuation<String?, Never>] = [:]
    // the executions `execute(_:within:)` gave up on, until their callers see it
    private var timedOut: Set<Int64> = []
    private var nextToken: Int64 = 1
    /// generated is the file a generated document was written to, removed with the next one and with the frame.
    private var generated: URL?
    private var strip: PageStrip.Content?
    private var colors = PageStrip.colors(ChromePalette.recompute(theme: nil), terminal: ChromePalette.defaultBackground)
    private var inset: Int32 = 0
    private var hovered: Int?
    /// styled is whether the page wears the theme as its look (`HtmlSource.themed`); theme is what it wears now.
    private let styled: Bool
    private var theme: HtmlOverlayTheme?
    private var pressed: Int?
    /// overlay is what the page was opened with, which bounds where its links may go (HtmlNavigationPolicy).
    private let overlay: HtmlOverlay
    /// prompting and promptsSilenced are the Mac's: one question at a time, and none after the user declined one.
    private var prompting = false
    private var promptsSilenced = false

    private static let borderColor: UInt32 = 0x808080

    private static func nullTerminatedUTF16(_ text: String) -> [UInt16] {
        var wide = Array(text.utf16)
        wide.append(0)
        return wide
    }

    /// `sharedProfile` is Settings ▸ System's shared web pages as the page opens: every page with a document of its own
    /// or a site's then takes the saved profile, so pages already open keep the one they opened with.
    init(parent: HWND?, dataFolder: URL, page overlay: HtmlOverlay, sharedProfile: Bool, tooltip: UnsafeMutableRawPointer?,
         onClose: @escaping () -> Void) {
        switch overlay.source {
        // a --persistent URL page keeps a login, as a Mac's HtmlOverlayRegistry.storage
        case .url where overlay.persistent: usesSavedStore = true
        case .file, .url, .document, .replica: usesSavedStore = sharedProfile
        case .image, .markdown, .text, .pdf, .unreadable: usesSavedStore = false
        }
        self.tooltip = tooltip
        self.onClose = onClose
        self.overlay = overlay
        styled = overlay.source.themed(linked: overlay.replicaOf != nil)
        let instance = GetModuleHandleW(nil)
        let className = Self.nullTerminatedUTF16("agterm-page-overlay")
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = pageOverlayFrameProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        let host = CreateWindowExW(0, className, nil, DWORD(WS_CHILD) | DWORD(WS_CLIPCHILDREN) | DWORD(WS_CLIPSIBLINGS),
                                   0, 0, 1, 1, parent, nil, instance, nil)
        window = host
        // a page with its own document or a site's gets an InPrivate profile of its own, so no other page reads its
        // cookies or storage; agterm's own viewers share one; all run in the browser of the saved profile
        let mode: Int32
        switch overlay.source {
        case _ where usesSavedStore: mode = NT_PAGE_SAVED
        case .file, .url, .document, .replica: mode = NT_PAGE_ISOLATED
        case .image, .markdown, .text, .pdf, .unreadable: mode = NT_PAGE_SHARED
        }
        if let host {
            pageFrames[host] = self
            page = Self.nullTerminatedUTF16(dataFolder.path).withUnsafeBufferPointer {
                nt_page_create(UnsafeMutableRawPointer(host), $0.baseAddress, mode)
            }
        }
    }

    /// applyTheme gives later documents `theme`, as a Mac's HtmlOverlayPage.applyTheme does; true when the page wears
    /// it as its look and so should show its document again. Nothing runs in the live document.
    @discardableResult
    func applyTheme(_ theme: HtmlOverlayTheme) -> Bool {
        guard let page, theme != self.theme else { return false }
        let first = self.theme == nil
        self.theme = theme
        let canvas = styled ? UInt32(theme.background.dropFirst(), radix: 16) ?? UInt32.max : UInt32.max
        Self.nullTerminatedUTF16(PageTheme.script(theme, styled: styled) + ";\n" + PageShortcutKeys.script).withUnsafeBufferPointer {
            nt_page_theme(page, $0.baseAddress, canvas)
        }
        return styled && !first
    }

    /// place puts the frame at `rect`, `border` pixels around the strip and the page; a nil `strip` gives the page it all.
    func place(_ rect: NativeOverlay.Rect, border: Int32, shown: Bool, strip: PageStrip.Content?, colors: PageStrip.Colors) {
        SetWindowPos(window, nil, rect.x, rect.y, rect.width, rect.height,
                     UINT(SWP_NOACTIVATE) | UINT(shown ? SWP_SHOWWINDOW : SWP_HIDEWINDOW))
        inset = max(border, 0)
        let width = max(rect.width - 2 * inset, 1), height = max(rect.height - 2 * inset, 1)
        let header = strip == nil ? 0 : min(PageStrip.height(dpi: dpi), max(height - 1, 0))
        if let page { nt_page_move(page, inset, inset + header, width, height - header) }
        if strip?.buttons != self.strip?.buttons { hovered = nil }
        self.strip = strip
        self.colors = colors
        updateTooltips()
        InvalidateRect(window, nil, false)
    }

    var shown: Bool { IsWindowVisible(window) }

    func focus() {
        if let page { nt_page_focus(page) }
    }

    /// keysOff is upstream #1176's failed page: while the page's model reads failed, the app's chords work over it, a
    /// bare Esc or Ctrl+. closes it as `PageEscapeKeys`, and its document under the error gets no keys.
    func keysOff(_ off: Bool) {
        if let page { nt_page_keys_off(page, off ? 1 : 0) }
    }

    var hasFocus: Bool {
        guard let window, let focused = GetFocus() else { return false }
        return focused == window || IsChild(window, focused)
    }

    // MARK: strip

    private var dpi: UInt32 { window.map { GetDpiForWindow($0) } ?? 96 }

    private var layout: PageStrip.Layout {
        var client = RECT()
        GetClientRect(window, &client)
        return PageStrip.Layout(width: client.right - 2 * inset, dpi: dpi, leading: strip?.leading.count ?? 0,
                                trailing: strip?.trailing.count ?? 0)
    }

    /// button is the strip button under the frame's client point (`x`, `y`).
    private func button(x: Int32, y: Int32) -> Int? {
        guard let strip, let index = layout.button(x: x - inset, y: y - inset),
              !strip.disabled.contains(strip.buttons[index]) else { return nil }
        return index
    }

    private func updateTooltips() {
        let layout = self.layout
        let buttons = strip?.buttons ?? []
        for slot in 0..<8 {
            let tip = slot < buttons.count ? Self.nullTerminatedUTF16(buttons[slot].label) : [0]
            let span = slot < layout.buttons.count ? layout.buttons[slot] : .init(left: 0, right: 0)
            nt_tooltip_set(tooltip, UnsafeMutableRawPointer(window), UInt(slot + 1), inset + span.left, inset + layout.buttonTop,
                           inset + span.right, inset + layout.buttonBottom, tip)
        }
    }

    fileprivate func paint() {
        guard let strip else {
            nt_page_frame_paint(UnsafeMutableRawPointer(window), dpi, inset, ChromePalette.colorref(Self.borderColor), nil)
            return
        }
        let layout = self.layout
        let ref = ChromePalette.colorref
        let buttons = strip.buttons.indices.map { index in
            let state: Int32 = pressed == index ? (hovered == index ? 2 : 1) : (pressed == nil && hovered == index ? 1 : 0)
            let disabled = strip.disabled.contains(strip.buttons[index])
            return nt_page_strip_button(left: layout.buttons[index].left, right: layout.buttons[index].right,
                                        glyph: strip.buttons[index].glyph, state: disabled ? 0 : state,
                                        color: ref(disabled ? colors.disabled : colors.text))
        }
        let dpi = self.dpi
        let identity = Self.nullTerminatedUTF16(strip.identity)
        let title = Self.nullTerminatedUTF16(strip.title ?? "")
        identity.withUnsafeBufferPointer { identity in
            title.withUnsafeBufferPointer { title in
                buttons.withUnsafeBufferPointer { buttons in
                    var painted = nt_page_strip(
                        height: PageStrip.height(dpi: dpi), label_left: layout.label.left, label_right: layout.label.right,
                        button_top: layout.buttonTop, button_bottom: layout.buttonBottom, identity: identity.baseAddress,
                        title: strip.title == nil ? nil : title.baseAddress, buttons: buttons.baseAddress,
                        button_count: Int32(buttons.count), background: ref(colors.background), text: ref(colors.text),
                        title_color: ref(colors.title), separator: ref(colors.separator), rule: ref(colors.rule),
                        hover: ref(colors.hover), pressed: ref(colors.pressed))
                    nt_page_frame_paint(UnsafeMutableRawPointer(window), dpi, inset, ref(Self.borderColor), &painted)
                }
            }
        }
    }

    fileprivate func mouseDown(x: Int32, y: Int32) {
        guard let index = button(x: x, y: y) else { return }
        pressed = index
        SetCapture(window)
        InvalidateRect(window, nil, false)
    }

    fileprivate func mouseMoved(x: Int32, y: Int32) {
        var track = TRACKMOUSEEVENT(cbSize: DWORD(MemoryLayout<TRACKMOUSEEVENT>.size), dwFlags: DWORD(TME_LEAVE), hwndTrack: window, dwHoverTime: 0)
        TrackMouseEvent(&track)
        let lit = button(x: x, y: y)
        guard lit != hovered else { return }
        hovered = lit
        InvalidateRect(window, nil, false)
    }

    fileprivate func mouseUp(x: Int32, y: Int32) {
        guard let released = pressed else { return }
        pressed = nil
        ReleaseCapture()
        InvalidateRect(window, nil, false)
        guard button(x: x, y: y) == released, let strip, strip.buttons.indices.contains(released) else { return }
        switch strip.buttons[released] {
        case .hide: onHide?()
        case .close: onClose()
        case let button: onNavigate?(button)
        }
    }

    fileprivate func captureLost() {
        guard pressed != nil else { return }
        pressed = nil
        InvalidateRect(window, nil, false)
    }

    fileprivate func left() {
        guard hovered != nil else { return }
        hovered = nil
        InvalidateRect(window, nil, false)
    }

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
            } else if token == 0, let chord = PageShortcutKeys.chord(fromMessage: json) {
                onChord?(chord)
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
        AppDialogs.present(request.prompt, owner: window) { [weak self] answer in
            guard let self else { return }
            prompting = false
            if answer.buttonID == PageNewWindow.open {
                NativeTerminal.openInBrowser(request.url.absoluteString)
            } else {
                promptsSilenced = true
            }
        }
    }

    static func drainAll() {
        for frame in pageFrames.values { frame.drain() }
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
        // any document written to the generated folder stands for its source, not only the latest: a regenerated page
        // (a theme change, a reload) still shows the one before it until its navigation commits (#730)
        if url.isFileURL, url.deletingLastPathComponent().lastPathComponent.caseInsensitiveCompare(Self.generatedFolder) == .orderedSame {
            return nil
        }
        return url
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

    func loadState() -> HtmlLoadState {
        guard let page else { return .failed }
        switch nt_page_state(page) {
        case 1: return .loaded
        case 0: return .loading
        default: return .failed
        }
    }

    func documentTitle() -> String? {
        guard let page, nt_page_state(page) == 1 else { return nil }
        return Self.text(page, nt_page_title)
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

    func destroy() {
        fileDrop?.close()
        fileDrop = nil
        for continuation in pending.values { continuation.resume(returning: nil) }
        pending = [:]
        onMessage = nil
        onEscape = nil
        onReload = nil
        onChord = nil
        onHide = nil
        onNavigate = nil
        strip = nil
        updateTooltips()
        removeGenerated()
        if let page { nt_page_destroy(page) }
        if let window { DestroyWindow(window) }
        self.page = nil
        window = nil
    }
}

private let pageOverlayFrameProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        guard let window, let frame = pageFrames[window] else { return DefWindowProcW(window, message, wParam, lParam) }
        let x = Int32(Int16(truncatingIfNeeded: lParam)), y = Int32(Int16(truncatingIfNeeded: lParam >> 16))
        switch message {
        case UINT(WM_NCHITTEST):
            // the sidebar divider and the sidebar panel's top edge are the parent's to drag
            if let parent = GetParent(window), SendMessageW(parent, UINT(NT_DIVIDER_HIT), 0, lParam) != 0 { return -1 } // HTTRANSPARENT
        case UINT(WM_PAINT):
            frame.paint()
            return 0
        case UINT(WM_ERASEBKGND):
            return 1
        case UINT(WM_LBUTTONDOWN):
            frame.mouseDown(x: x, y: y)
            return 0
        case UINT(WM_MOUSEMOVE):
            frame.mouseMoved(x: x, y: y)
            return 0
        case UINT(WM_LBUTTONUP):
            frame.mouseUp(x: x, y: y)
            return 0
        case UINT(WM_MOUSELEAVE):
            frame.left()
            return 0
        case UINT(WM_CAPTURECHANGED):
            frame.captureLost()
            return 0
        case UINT(WM_NCDESTROY):
            pageFrames[window] = nil
        default:
            break
        }
        return DefWindowProcW(window, message, wParam, lParam)
    }
}
