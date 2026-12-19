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

/// The sidebar panel (umputun/agterm#1261): the local store's file page in a page overlay frame above the sidebar footer,
/// under a strip whose chevron folds it, with Reload and Close. A folded page stays loaded at no height, so Expand shows it
/// again without a reload. Its document gets no keys, as a Mac's panel never takes the keyboard; Esc there goes back to
/// the terminal.
extension NativeShell {
    /// shownSidebarPanel is the store's panel, which only a local window shows.
    private var shownSidebarPanel: SidebarPanel? { serverName == nil ? localStore.sidebarPanel : nil }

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

    func sidebarPanelChanged() { layout() }

    func reloadSidebarPanel() {
        guard let view = sidebarPanelView, let page = shownSidebarPanel?.overlay, page.id == view.id else { return }
        loadSidebarPanelPage(view, page)
        refreshSidebarPanel(view)
    }

    var panelHosts: [NativeControlHost] { NativeApp.shells.filter { $0.serverName == nil } }

    // MARK: page

    private func makeSidebarPanelView(_ page: HtmlOverlay) -> SidebarPanelView {
        let frame = PageOverlayFrame(parent: window, dataFolder: stateDirectory.appendingPathComponent("WebView2"), page: page,
                                     tooltip: tooltip) { [weak self] in
            guard let self else { return }
            localStore.closeSidebarPanel()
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
            loadPageSource(view.frame, page, store: localStore)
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
        if page.loadState != state || page.loadError != error { localStore.setHtmlLoadState(view.id, state: state, error: error) }
        guard state == .loaded else { return }
        let history = view.frame.history
        let info = HtmlPageLocation.pageInfo(page, shown: view.frame.address(), title: view.frame.documentTitle(),
                                             canGoBack: history.back, canGoForward: history.forward)
        if info != page.current { localStore.setHtmlPage(view.id, info) }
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
            localStore.setSidebarPanelCollapsed(button == .collapse)
        case .reload:
            if localStore.reloadSidebarPanel() == nil { reloadSidebarPanel() }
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
