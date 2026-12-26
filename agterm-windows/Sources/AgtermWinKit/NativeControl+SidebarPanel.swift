import Foundation
import agtermCore

/// `sidebar.panel.*` (umputun/agterm#1261): a local window's HTML file page docked above its sidebar footer. The window's
/// store holds it, as a Mac's `ControlServer+SidebarPanel` keeps it, so the window's snapshot saves it and `tree` reads it
/// back; the shell draws what the store holds. A server window keeps its panel in its server's store, this PC's own as on
/// a Mac, and `tree --window` reads it from there.
extension NativeControl {
    static let sidebarPanelCommands: Set<agtermCore.Command> = [
        .sidebarPanelOpen, .sidebarPanelClose, .sidebarPanelReload, .sidebarPanelCollapse, .sidebarPanelExpand,
        .sidebarPanelHeight,
    ]

    public static let serverWindowPanelRefusal = "the server window is not open"

    static func sidebarPanel(_ request: ControlRequest, host: NativeControlHost) -> ControlResponse {
        let args = request.args
        var open: (html: String, height: Int, allWindows: Bool)?
        if request.cmd == .sidebarPanelOpen {
            // the checks and wording of agtermCore's ControlDispatcher+SidebarPanel
            guard let html = args?.html else { return failure("sidebar.panel.open requires an html file") }
            if let error = HtmlOverlay.grantError(file: html, grantRoot: args?.cwd) { return failure("sidebar.panel.open: \(error)") }
            let height = args?.height ?? SidebarPanel.defaultHeight
            guard height > 0 else { return failure("height must be a positive number of points") }
            let allWindows = args?.allWindows == true
            if allWindows, args?.window != nil { return failure("--all-windows and --window are exclusive") }
            open = (html, height, allWindows)
        }
        if request.cmd == .sidebarPanelHeight, (args?.height ?? 0) <= 0 {
            return failure("height must be a positive number of points")
        }
        func panel(_ html: String, height: Int) -> SidebarPanel {
            SidebarPanel(overlay: HtmlOverlay(source: .file(path: html, grantRoot: args?.cwd), javascript: args?.javascript == true),
                         height: height)
        }
        if let open, open.allWindows {
            let hosts = host.panelHosts
            guard !hosts.isEmpty else { return failure("no open window") }
            for shell in hosts {
                shell.panelStore?.openSidebarPanel(panel(open.html, height: open.height))
                shell.sidebarPanelChanged()
            }
            return ControlResponse(ok: true, result: ControlResult(text: "opened in \(hosts.count) window(s)"))
        }
        let target: NativeControlHost
        switch window(args?.window, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(.some(let id)):
            guard let shell = host.panelHost(id) else { return failure(serverWindowPanelRefusal) }
            target = shell
        case .success(nil): target = host
        }
        guard let store = target.panelStore else { return failure(serverWindowPanelRefusal) }
        switch request.cmd {
        case .sidebarPanelOpen:
            guard let open else { return failure(AppStore.noSidebarPanel) }
            let opened = panel(open.html, height: open.height)
            store.openSidebarPanel(opened)
            target.sidebarPanelChanged()
            return ControlResponse(ok: true, result: ControlResult(pageID: opened.overlay.id.uuidString))
        case .sidebarPanelClose:
            guard store.closeSidebarPanel() else { return failure(AppStore.noSidebarPanel) }
        case .sidebarPanelReload:
            guard store.sidebarPanel != nil else { return failure(AppStore.noSidebarPanel) }
            if let refusal = store.reloadSidebarPanel() { return failure(refusal.message) }
            target.reloadSidebarPanel()
        case .sidebarPanelHeight:
            // keeps the page loaded and a folded panel folded, as a drag on its edge does
            guard store.setSidebarPanelHeight(args?.height ?? 0) else { return failure(AppStore.noSidebarPanel) }
        default:
            guard store.setSidebarPanelCollapsed(request.cmd == .sidebarPanelCollapse) else { return failure(AppStore.noSidebarPanel) }
        }
        target.sidebarPanelChanged()
        return ControlResponse(ok: true)
    }
}
