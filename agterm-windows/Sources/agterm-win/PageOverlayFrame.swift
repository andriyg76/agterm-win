import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

private nonisolated(unsafe) var pageFrames: [HWND: PageOverlayFrame] = [:]

/// PageOverlayFrame hosts a WebView2 page over a session, in the same overlay rectangle as a program overlay.
@MainActor
final class PageOverlayFrame {
    private(set) var window: HWND?
    private var page: UnsafeMutableRawPointer?
    private let closeButton: HWND?
    fileprivate let onClose: () -> Void
    /// onMessage takes each `chrome.webview.postMessage` JSON from the top document but `PageEscape.message`.
    var onMessage: ((String) -> Void)?
    /// onEscape takes an Esc or Ctrl+. a viewer page left unhandled (PageEscape).
    var onEscape: (() -> Void)?
    private var pending: [Int64: CheckedContinuation<String?, Never>] = [:]
    private var nextToken: Int64 = 1
    /// generated is the file a generated document was written to, removed with the next one and with the frame.
    private var generated: URL?

    private static func nullTerminatedUTF16(_ text: String) -> [UInt16] {
        var wide = Array(text.utf16)
        wide.append(0)
        return wide
    }

    init(parent: HWND?, dataFolder: URL, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let instance = GetModuleHandleW(nil)
        let className = Self.nullTerminatedUTF16("agterm-page-overlay")
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = pageOverlayFrameProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))
            windowClass.hbrBackground = GetSysColorBrush(COLOR_BTNFACE)
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        let host = CreateWindowExW(0, className, nil, DWORD(WS_CHILD) | DWORD(WS_CLIPCHILDREN) | DWORD(WS_CLIPSIBLINGS),
                                   0, 0, 1, 1, parent, nil, instance, nil)
        window = host
        closeButton = host.flatMap {
            CreateWindowExW(0, Self.nullTerminatedUTF16("BUTTON"), Self.nullTerminatedUTF16("×"),
                            DWORD(WS_CHILD) | DWORD(WS_VISIBLE) | DWORD(WS_TABSTOP) | DWORD(BS_PUSHBUTTON),
                            0, 0, 1, 1, $0, nil, instance, nil)
        }
        if let host {
            pageFrames[host] = self
            page = Self.nullTerminatedUTF16(dataFolder.path).withUnsafeBufferPointer {
                nt_page_create(UnsafeMutableRawPointer(host), $0.baseAddress)
            }
        }
    }

    func place(_ rect: NativeOverlay.Rect, border: Int32, shown: Bool) {
        SetWindowPos(window, nil, rect.x, rect.y, rect.width, rect.height,
                     UINT(SWP_NOACTIVATE) | UINT(shown ? SWP_SHOWWINDOW : SWP_HIDEWINDOW))
        let inset = max(border, 0)
        let width = max(rect.width - 2 * inset, 1), height = max(rect.height - 2 * inset, 1)
        let buttonSize = closeButton == nil ? 0 : MulDiv(28, Int32(GetDpiForWindow(window)), 96)
        let header = min(buttonSize, max(height - 1, 0))
        if let closeButton {
            let buttonWidth = min(buttonSize, width)
            SetWindowPos(closeButton, nil, inset + width - buttonWidth, inset, buttonWidth, header, UINT(SWP_NOACTIVATE))
        }
        if let page { nt_page_move(page, inset, inset + header, width, height - header) }
    }

    var shown: Bool { IsWindowVisible(window) }

    func focus() {
        if let page { nt_page_focus(page) }
    }

    var hasFocus: Bool {
        guard let window, let focused = GetFocus() else { return false }
        return focused == window || IsChild(window, focused)
    }

    fileprivate func isCloseButton(_ sender: LPARAM) -> Bool {
        guard let closeButton else { return false }
        return sender == LPARAM(Int(bitPattern: closeButton))
    }

    func load(file path: String) {
        guard let page else { return }
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        Self.nullTerminatedUTF16(normalized).withUnsafeBufferPointer {
            nt_page_navigate_file(page, $0.baseAddress)
        }
    }

    func load(url: URL) {
        guard let page else { return }
        Self.nullTerminatedUTF16(url.absoluteString).withUnsafeBufferPointer {
            nt_page_navigate_url(page, $0.baseAddress)
        }
    }

    func load(html: String) {
        guard let page else { return }
        Self.nullTerminatedUTF16(html).withUnsafeBufferPointer { nt_page_navigate_html(page, $0.baseAddress) }
    }

    /// load(document:) shows HTML the app generated. It goes through a file because NavigateToString stops at 2 MB,
    /// under a text page's budget.
    func load(document html: String) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-pages", isDirectory: true)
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
            if token == 0, json == PageEscape.message {
                onEscape?()
            } else if token == 0 {
                onMessage?(json)
            } else if let continuation = pending.removeValue(forKey: token) {
                continuation.resume(returning: json == "null" ? nil : json)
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
        let length = read(page, &buffer, Int32(buffer.count))
        guard length > 0, length < buffer.count else { return nil }
        return String(decoding: buffer.prefix(Int(length)), as: UTF16.self)
    }

    func destroy() {
        for continuation in pending.values { continuation.resume(returning: nil) }
        pending = [:]
        onMessage = nil
        onEscape = nil
        removeGenerated()
        if let page { nt_page_destroy(page) }
        if let window { DestroyWindow(window) }
        self.page = nil
        window = nil
    }
}

private let pageOverlayFrameProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        if let window {
            switch message {
            case UINT(WM_COMMAND) where wParam >> 16 & 0xFFFF == WPARAM(BN_CLICKED):
                if let frame = pageFrames[window], frame.isCloseButton(lParam) {
                    frame.onClose()
                    return 0
                }
            case UINT(WM_NCDESTROY):
                pageFrames[window] = nil
            default:
                break
            }
        }
        return DefWindowProcW(window, message, wParam, lParam)
    }
}
