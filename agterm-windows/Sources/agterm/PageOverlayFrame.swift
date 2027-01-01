import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

private nonisolated(unsafe) var pageFrames: [HWND: PageOverlayFrame] = [:]

/// PageOverlayFrame hosts a page over a session, in the same overlay rectangle as a program overlay, under the
/// strip it paints itself (PageStrip) unless the page is chromeless.
@MainActor
final class PageOverlayFrame {
    private(set) var window: HWND?
    static var savedStorePages: Int { pageFrames.values.filter(\.usesSavedStore).count }
    /// zoom is the one zoom every page shows at, as a Mac's HtmlOverlayRegistry.zoom; onZoom saves a change the user made.
    static var zoom = 1.0
    static var onZoom: ((Double) -> Void)?
    private let tooltip: UnsafeMutableRawPointer?
    private let onClose: () -> Void
    /// onHide hides the page from its strip's Hide, with the page's own scope.
    var onHide: (() -> Void)?
    /// onNavigate takes the strip's other buttons: history, Reload, Open in Browser, Show in Explorer and Copy Link.
    var onNavigate: ((PageStrip.Button) -> Void)?
    /// web is the WebView2 page under the strip, which a loader drives directly; nil for a page `text` draws.
    let web: WebOverlayPage?
    /// text is the native text or log page under the strip (#862), nil for a page WebView2 draws.
    let text: NativeTextPage?
    /// page is what the frame shows under its strip, whichever renderer draws it.
    let page: any OverlayPage
    /// calls is what a local `--js` file page's document offers to `agtermctl call` and sends through `agterm.emit`.
    var calls: PageCalls?
    private var strip: PageStrip.Content?
    private var colors = PageStrip.colors(ChromePalette.recompute(theme: nil), terminal: ChromePalette.defaultBackground)
    private var inset: Int32 = 0
    /// accent is the theme's main button color, Submit's face on a review's strip.
    private var accent: UInt32 = 0x3478F6
    private var hovered: Int?
    private var pressed: Int?
    private static let borderColor: UInt32 = 0x808080
    /// alarmColor is a problem's text in the title's place.
    private static let alarmColor: UInt32 = 0xE5484D
    /// tooltipSlots covers the most buttons a strip has: a review's eight and "…".
    private static let tooltipSlots = 12

    private static func nullTerminatedUTF16(_ text: String) -> [UInt16] {
        var wide = Array(text.utf16)
        wide.append(0)
        return wide
    }

    /// `sharedProfile` is Settings ▸ System's shared web pages as the page opens: every page with a document of its own
    /// or a site's then takes the saved profile, so pages already open keep the one they opened with.
    init(parent: HWND?, dataFolder: URL, page overlay: HtmlOverlay, sharedProfile: Bool, tooltip: UnsafeMutableRawPointer?,
         onClose: @escaping () -> Void) {
        let saved: Bool
        switch overlay.source {
        // a --persistent URL page keeps a login, as a Mac's HtmlOverlayRegistry.storage
        case .url where overlay.persistent: saved = true
        case .file, .url, .document, .replica: saved = sharedProfile
        case .image, .markdown, .text, .pdf, .files, .unreadable, .review: saved = false
        }
        self.tooltip = tooltip
        self.onClose = onClose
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
        // a text page RichEdit cannot draw opens in WebView2, slower but the same page
        if NativeTextPage.renders(overlay), let native = NativeTextPage(host: host) {
            text = native
            web = nil
            page = native
        } else {
            if NativeTextPage.renders(overlay) { log(.outcome(false), "page: windowless RichEdit did not start; the text page opens in WebView2") }
            let browser = WebOverlayPage(host: host, dataFolder: dataFolder, overlay: overlay, usesSavedStore: saved)
            text = nil
            web = browser
            page = browser
        }
        if let host { pageFrames[host] = self }
        page.setZoom(Self.zoom)
        page.onZoom = { Self.setZoom($0) }
    }

    /// bounded keeps a zoom within the Mac's ladder, 50% to 300%.
    static func bounded(_ zoom: Double) -> Double { zoom.isFinite ? min(3, max(0.5, zoom)) : 1 }

    /// setZoom shows every page at `zoom`, as a zoom made in one page does on a Mac.
    static func setZoom(_ zoom: Double) {
        let zoom = bounded((zoom * 100).rounded() / 100)
        Self.zoom = zoom
        for frame in pageFrames.values { frame.page.setZoom(zoom) }
        onZoom?(zoom)
    }

    /// usesSavedStore is true for a page on the saved profile that `browser.clear` empties, as on a Mac.
    var usesSavedStore: Bool { page.usesSavedStore }

    /// applyTheme gives later documents `theme`; true when the page should show its document again (OverlayPage.applyTheme).
    @discardableResult
    func applyTheme(_ theme: HtmlOverlayTheme) -> Bool {
        accent = PageStrip.accent(theme) ?? accent
        return page.applyTheme(theme)
    }

    /// stripWidth is the strip's width in pixels, which a review's strip is laid out to.
    var stripWidth: Int32 {
        var client = RECT()
        GetClientRect(window, &client)
        return client.right - 2 * inset
    }

    /// place puts the frame at `rect`, `border` pixels around the strip and the page; a nil `strip` gives the page it all.
    func place(_ rect: NativeOverlay.Rect, border: Int32, shown: Bool, strip: PageStrip.Content?, colors: PageStrip.Colors) {
        SetWindowPos(window, nil, rect.x, rect.y, rect.width, rect.height,
                     UINT(SWP_NOACTIVATE) | UINT(shown ? SWP_SHOWWINDOW : SWP_HIDEWINDOW))
        inset = max(border, 0)
        let width = max(rect.width - 2 * inset, 1), height = max(rect.height - 2 * inset, 1)
        let header = strip == nil ? 0 : min(PageStrip.height(dpi: dpi), max(height - 1, 0))
        page.move(x: inset, y: inset + header, width: width, height: height - header)
        if strip?.buttons != self.strip?.buttons { hovered = nil }
        self.strip = strip
        self.colors = colors
        updateTooltips()
        InvalidateRect(window, nil, false)
    }

    var shown: Bool { IsWindowVisible(window) }

    func focus() { page.focus() }

    /// keysOff is upstream #1176's failed page (OverlayPage.keysOff).
    func keysOff(_ off: Bool) { page.keysOff(off) }

    /// showFailure keeps the keys off a failed `overlay` and covers it with the failure card (WebOverlayPage.showFailure).
    func showFailure(_ overlay: HtmlOverlay, keysOff off: Bool) {
        keysOff(off)
        web?.showFailure(overlay.loadState == .failed ? overlay.loadError ?? "" : nil)
    }

    var hasFocus: Bool {
        guard let window, let focused = GetFocus() else { return false }
        return focused == window || IsChild(window, focused)
    }


    func address() -> URL? { page.address() }
    var history: (back: Bool, forward: Bool) { page.history }
    func go(back: Bool) -> Bool { page.go(back: back) }
    func reload() { page.reload() }
    func loadState() -> HtmlLoadState { page.loadState() }
    func documentTitle() -> String? { page.documentTitle() }
    func loadError() -> String? { page.loadError() }

    static func drainAll() {
        for frame in pageFrames.values { frame.web?.drain() }
    }

    // MARK: strip

    private var dpi: UInt32 { window.map { GetDpiForWindow($0) } ?? 96 }

    private var layout: PageStrip.Layout {
        var client = RECT()
        GetClientRect(window, &client)
        var labels: [Int: Int32] = [:]
        for (index, button) in (strip?.trailing ?? []).enumerated() { if let face = strip?.faces[button] { labels[index] = face.width } }
        return PageStrip.Layout(width: client.right - 2 * inset, dpi: dpi, leading: strip?.leading.count ?? 0,
                                trailing: strip?.trailing.count ?? 0, labels: labels)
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
        for slot in 0..<Self.tooltipSlots {
            let tip = slot < buttons.count ? Self.nullTerminatedUTF16(strip?.tip(buttons[slot]) ?? "") : [0]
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
        // every text button's label, null-terminated, in one buffer the buttons point into while the strip paints
        var labels: [UInt16] = []
        var offsets: [Int: Int] = [:]
        for (index, button) in strip.buttons.enumerated() {
            guard let face = strip.faces[button] else { continue }
            offsets[index] = labels.count
            labels += Array(face.label.utf16) + [0]
        }
        let dpi = self.dpi
        let identity = Self.nullTerminatedUTF16(strip.identity)
        let title = Self.nullTerminatedUTF16(strip.title ?? "")
        let titleColor = strip.alarm ? Self.alarmColor : colors.title
        labels.withUnsafeBufferPointer { labels in
        let buttons = strip.buttons.indices.map { index in
            let state: Int32 = pressed == index ? (hovered == index ? 2 : 1) : (pressed == nil && hovered == index ? 1 : 0)
            let button = strip.buttons[index]
            let disabled = strip.disabled.contains(button)
            guard let face = strip.faces[button], let offset = offsets[index], let base = labels.baseAddress else {
                return nt_page_strip_button(left: layout.buttons[index].left, right: layout.buttons[index].right,
                                            glyph: button.glyph, state: disabled ? 0 : state,
                                            color: ref(disabled ? colors.disabled : colors.text), text: nil, fill: NT_STRIP_NO_FILL)
            }
            let look = PageStrip.face(face.style, colors: colors, accent: accent, disabled: disabled)
            return nt_page_strip_button(left: layout.buttons[index].left, right: layout.buttons[index].right, glyph: 0,
                                        state: disabled ? 0 : state, color: ref(look.text), text: base + offset, fill: ref(look.fill))
        }
        identity.withUnsafeBufferPointer { identity in
            title.withUnsafeBufferPointer { title in
                buttons.withUnsafeBufferPointer { buttons in
                    var painted = nt_page_strip(
                        height: PageStrip.height(dpi: dpi), label_left: layout.label.left, label_right: layout.label.right,
                        button_top: layout.buttonTop, button_bottom: layout.buttonBottom, identity: identity.baseAddress,
                        title: strip.title == nil ? nil : title.baseAddress, buttons: buttons.baseAddress,
                        button_count: Int32(buttons.count), background: ref(colors.background), text: ref(colors.text),
                        title_color: ref(titleColor), separator: ref(colors.separator), rule: ref(colors.rule),
                        hover: ref(colors.hover), pressed: ref(colors.pressed), title_first: strip.titleFirst ? 1 : 0)
                    nt_page_frame_paint(UnsafeMutableRawPointer(window), dpi, inset, ref(Self.borderColor), &painted)
                }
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

    func destroy() {
        calls?.documentGone()
        calls = nil
        onHide = nil
        onNavigate = nil
        strip = nil
        updateTooltips()
        page.close()
        if let window { DestroyWindow(window) }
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
