import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// SidebarPanelView is the page drawing a window's sidebar panel, and the band the last layout gave it.
@MainActor
final class SidebarPanelView {
    let id: Foundation.UUID
    let frame: PageOverlayFrame
    var rect = RECT()

    init(id: Foundation.UUID, frame: PageOverlayFrame) {
        self.id = id
        self.frame = frame
    }
}

/// The sidebar panel (umputun/agterm#1261): the window's file page in a page overlay frame above the sidebar footer,
/// under a strip whose chevron folds it, with Reload and Close. A folded page stays loaded at no height, so Expand shows it
/// again without a reload. Its document gets no keys, as a Mac's panel never takes the keyboard; Esc there goes back to
/// the terminal.
extension NativeShell {
    /// panelStore holds the window's panel: the local store, or a server window's server store, where the panel is this
    /// PC's own and saved with the window's view state; nil for a server window whose server is not started.
    var panelStore: AppStore? {
        guard let serverName else { return localStore }
        return server(serverName)?.remote.store
    }

    private var shownSidebarPanel: SidebarPanel? { panelStore?.sidebarPanel }

    /// sidebarPanelHeight is the panel's band above a `column` pixels tall sidebar: its strip while folded, else the strip
    /// and the requested height, at most `SidebarPanel.maxShare` of the column as on a Mac.
    func sidebarPanelHeight(column: Int32) -> Int32 {
        guard let panel = shownSidebarPanel, sidebarShown, column > 0 else { return 0 }
        let strip = PageStrip.height(dpi: dpi)
        let page = scaled(Int32(clamping: min(panel.height, 10_000)))
        let cap = max(Int32(Double(column) * SidebarPanel.maxShare), strip)
        return min(panel.collapsed ? strip : strip + page, cap, column)
    }

    /// placeSidebarPanel shows the store's panel in `rect`, making its page for a new panel and dropping the old one's.
    func placeSidebarPanel(_ rect: RECT) {
        guard let panel = shownSidebarPanel else { return dropSidebarPanelView() }
        if let view = sidebarPanelView, view.id != panel.overlay.id { dropSidebarPanelView() }
        let view = sidebarPanelView ?? makeSidebarPanelView(panel.overlay)
        view.rect = rect
        refreshSidebarPanel(view)
    }

    func dropSidebarPanelView() {
        sidebarPanelView?.frame.destroy()
        sidebarPanelView = nil
    }

    /// sidebarPanelStateChanged takes the page's load reports into the store and the strip's title.
    func sidebarPanelStateChanged() {
        if let view = sidebarPanelView { refreshSidebarPanel(view) }
    }

    /// sidebarPanelChromeChanged gives the panel's page and strip the current theme.
    func sidebarPanelChromeChanged() {
        guard let view = sidebarPanelView, let page = shownSidebarPanel?.overlay, page.id == view.id else { return }
        if view.frame.applyTheme(PageTheme.theme(NativeTerminal.theme)) {
            if view.frame.address() != nil { view.frame.reload() } else { loadSidebarPanelPage(view, page) }
        }
        refreshSidebarPanel(view)
    }

    // MARK: NativeControlHost

    func sidebarPanelChanged() {
        if let serverName { server(serverName)?.remote.saveViewState() }
        layout()
    }

    func reloadSidebarPanel() {
        guard let view = sidebarPanelView, let page = shownSidebarPanel?.overlay, page.id == view.id else { return }
        loadSidebarPanelPage(view, page)
        refreshSidebarPanel(view)
    }

    var panelHosts: [NativeControlHost] { NativeApp.shells.filter { $0.panelStore != nil } }

    func panelHost(_ window: Foundation.UUID) -> NativeControlHost? {
        NativeApp.shells.first { $0.windowID == window && $0.serverName != nil && $0.panelStore != nil }
    }

    // MARK: resize

    /// onSidebarPanelEdge is whether a client point is on the open panel's top edge, where a drag sets its height; the
    /// sidebar divider keeps its own grab zone at the right.
    func onSidebarPanelEdge(x: Int32, y: Int32) -> Bool {
        guard let view = sidebarPanelView, let panel = shownSidebarPanel, panel.overlay.id == view.id, !panel.collapsed,
              sidebarShown, view.rect.bottom > view.rect.top else { return false }
        let slop = scaled(Self.dividerSlop)
        return x >= 0 && x < sidebarWidth - slop && abs(y - view.rect.top) <= slop
    }

    func onSidebarPanelEdge(screen lParam: LPARAM) -> Bool {
        var point = POINT(x: Int32(Int16(truncatingIfNeeded: lParam)), y: Int32(Int16(truncatingIfNeeded: lParam >> 16)))
        ScreenToClient(window, &point)
        return onSidebarPanelEdge(x: point.x, y: point.y)
    }

    /// sidebarPanelResizeDrag sets the page's height in points from the edge's position `y`, within what the panel can
    /// show, saving it when the drag `ended`.
    func sidebarPanelResizeDrag(y: Int32, ended: Bool) {
        guard let view = sidebarPanelView, let store = panelStore, store.sidebarPanel != nil else { return }
        let strip = PageStrip.height(dpi: dpi)
        let column = view.rect.bottom - contentSpan.top
        let most = max(Int32(Double(column) * SidebarPanel.maxShare) - strip, 1)
        let pixels = min(max(view.rect.bottom - y - strip, scaled(Self.sidebarPanelLeast)), most)
        let points = max(Int((Double(pixels) * 96 / Double(dpi)).rounded()), 1)
        store.setSidebarPanelHeight(points, save: ended)
        if ended { sidebarPanelChanged() } else { layout() }
    }

    /// sidebarPanelLeast is the page height in points a drag leaves at least, so the panel never shrinks to its strip.
    static let sidebarPanelLeast: Int32 = 40

    // MARK: page

    private func makeSidebarPanelView(_ page: HtmlOverlay) -> SidebarPanelView {
        let frame = PageOverlayFrame(parent: window, dataFolder: stateDirectory.appendingPathComponent("WebView2"), page: page,
                                     tooltip: tooltip) { [weak self] in
            guard let self else { return }
            panelStore?.closeSidebarPanel()
            sidebarPanelChanged()
        }
        frame.applyTheme(PageTheme.theme(NativeTerminal.theme))
        frame.onNavigate = { [weak self] in self?.sidebarPanelButton($0) }
        frame.onEscape = { [weak self] in self?.focus() }
        let view = SidebarPanelView(id: page.id, frame: frame)
        sidebarPanelView = view
        loadSidebarPanelPage(view, page)
        log("native shell: sidebar panel \(page.id)")
        return view
    }

    private func loadSidebarPanelPage(_ view: SidebarPanelView, _ page: HtmlOverlay) {
        switch page.source {
        case .file(let path, let grant):
            view.frame.setStartScript(Self.pageStartScript(javascript: page.javascript, acceptsFiles: false))
            view.frame.onMessage = { [weak self, weak view] json in
                guard let self, let view else { return }
                sidebarPanelBridgeRequest(view, file: path, grant: grant, json: json)
            }
            if let store = panelStore { loadPageSource(view.frame, page, store: store) }
        case .unreadable(let reason):
            let text = reason.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            view.frame.load(html: "<p style=\"font: 12px 'Segoe UI'; text-align: center\">\(text)</p>")
        default:
            break
        }
    }

    private func refreshSidebarPanel(_ view: SidebarPanelView) {
        recordSidebarPanelLoad(view)
        guard let panel = shownSidebarPanel, panel.overlay.id == view.id else { return }
        let rect = view.rect
        let strip = PageStrip.Content(identity: Self.sidebarPanelTitle(panel.overlay).uppercased(), title: nil,
                                      leading: [panel.collapsed ? .expand : .collapse], trailing: [.reload, .close])
        view.frame.place(NativeOverlay.Rect(x: rect.left, y: rect.top, width: rect.right - rect.left, height: rect.bottom - rect.top),
                         border: 0, shown: sidebarShown && rect.bottom > rect.top, strip: strip, colors: pageStripColors)
        view.frame.keysOff(true)
    }

    /// recordSidebarPanelLoad writes what the page reports into the store, which `tree.sidebarPanel` reads, only when it
    /// changed.
    private func recordSidebarPanelLoad(_ view: SidebarPanelView) {
        guard let page = shownSidebarPanel?.overlay, page.id == view.id, !page.loadFailurePinned else { return }
        let state = view.frame.loadState(), error = view.frame.loadError()
        guard let store = panelStore else { return }
        if page.loadState != state || page.loadError != error { store.setHtmlLoadState(view.id, state: state, error: error) }
        guard state == .loaded else { return }
        let history = view.frame.history
        let info = HtmlPageLocation.pageInfo(page, shown: view.frame.address(), title: view.frame.documentTitle(),
                                             canGoBack: history.back, canGoForward: history.forward)
        if info != page.current { store.setHtmlPage(view.id, info) }
    }

    /// sidebarPanelTitle is the page's own title, else its file's name, as a Mac's panel header shows it.
    private static func sidebarPanelTitle(_ page: HtmlOverlay) -> String {
        if let title = page.current?.title, !title.isEmpty { return title }
        guard case .file(let path, _) = page.source else { return "" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private func sidebarPanelButton(_ button: PageStrip.Button) {
        switch button {
        case .collapse, .expand:
            panelStore?.setSidebarPanelCollapsed(button == .collapse)
        case .reload:
            if let store = panelStore, store.reloadSidebarPanel() == nil { reloadSidebarPanel() }
        default:
            return
        }
        sidebarPanelChanged()
    }

    /// sidebarPanelBridgeRequest runs a panel page's request as a page overlay's runs, placed by `HtmlBridge` for a panel:
    /// session defaults follow the window's selection, and the page's own overlay close and reload act on the panel.
    private func sidebarPanelBridgeRequest(_ view: SidebarPanelView, file: String, grant: String?, json: String) {
        guard let message = WindowsHtmlBridgeScripts.request(fromMessage: json) else { return }
        let panel = HtmlBridgePanel(window: windowID.uuidString, session: selected)
        let frame = view.frame
        Task { @MainActor in
            let script: String
            if !WindowsHtmlBridgeScripts.servesLocalFile(source: frame.address()?.absoluteString ?? "", file: file, grant: grant) {
                script = WindowsHtmlBridgeScripts.failureScript(id: message.id, error: "navigation left the page's files")
            } else {
                switch HtmlBridge.request(from: message.request, panel: panel) {
                case .failure(let refusal):
                    script = WindowsHtmlBridgeScripts.failureScript(id: message.id, error: refusal.message)
                case .success(let request):
                    script = WindowsHtmlBridgeScripts.replyScript(id: message.id, response: await NativeApp.handle(request))
                }
            }
            _ = await frame.execute(script)
        }
    }
}
