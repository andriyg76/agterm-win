import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// Terminal zoom fills the window with one surface, as agterm-linux's `AppControllerZoom` does: the sidebar and the
/// other panes step aside, and the split ratio, focus and sidebar setting stay as they were, so leaving restores them.
/// A local session's surfaces live on its store row, so the core predicates judge them; the running server session's
/// panes and overlay are this viewer's own terminals, judged here.
extension NativeShell {
    var zoomed: Bool { zoom.target != nil }

    /// zoomSurface is the zoomed surface while the zoom is on session `id`.
    func zoomSurface(of id: Foundation.UUID?) -> TerminalZoomSurface? {
        guard case let .session(sessionID, surface)? = zoom.target, sessionID == id else { return nil }
        return surface
    }

    var activeZoomTarget: TerminalZoomTarget? {
        guard let selected, dashboard == nil else { return nil }
        if let session = local(selected) {
            return TerminalZoomSurface.allCases.first { $0.isActive(in: session.stored) }.map { .session(selected, $0) }
        }
        guard serverRowInView != nil, serverPageOverlays[selected].map({ $0.hidden }) != false else { return nil }
        if serverOverlays[selected].map({ !$0.state.hidden }) == true { return .session(selected, .overlay) }
        return .session(selected, NativePane.onScreen(split: serverSplit, scratchShown: serverScratchShown).zoomSurface)
    }

    func zoomAvailable(_ target: TerminalZoomTarget) -> Bool {
        guard case let .session(id, surface) = target else { return false }
        if let session = local(id) { return surface.isAvailable(in: session.stored) }
        return zoomTerminal(id, surface) != nil
    }

    /// zoomTerminal is the terminal a zoom on `surface` of session `id` shows, nil when there is none.
    func zoomTerminal(_ id: Foundation.UUID, _ surface: TerminalZoomSurface) -> NativeTerminal? {
        if let session = local(id) {
            switch surface {
            case .primary: return session.terminal
            case .split: return session.splitTerminal
            case .scratch: return session.scratch
            case .overlay: return session.overlay?.terminal
            case .overlayLeft, .overlayRight: return nil
            }
        }
        guard id == running else { return nil }
        switch surface {
        case .primary: return remoteTerminal
        case .split: return serverSplit == nil ? nil : serverPane(.split)
        case .scratch: return serverPane(.scratch)
        case .overlay: return serverOverlays[id].flatMap { $0.state.hidden ? nil : $0.terminal }
        case .overlayLeft, .overlayRight: return nil
        }
    }

    /// toggleZoom is View ▸ Toggle Terminal Zoom: leave a zoom, else zoom the surface in view.
    func toggleZoom() {
        if zoomed {
            zoom.clear()
        } else {
            guard let target = activeZoomTarget, zoomAvailable(target) else { return }
            zoom.set(.on, target: target)
        }
        zoomChanged()
    }

    /// zoomChanged lays the window out for the zoom: a target on another session selects it first, and one that no
    /// longer exists ends the zoom.
    func zoomChanged() {
        if let target = zoom.target, !zoomAvailable(target) { zoom.clear() }
        if case let .session(id, _)? = zoom.target {
            if dashboard != nil { closeDashboard(refocus: false) }
            closePalette(refocus: false, why: "zoom")
            ShowWindow(findBar, SW_HIDE)
            if selected != id { select(id) }
        }
        layout()
        titleChanged()
        focus()
    }

    /// clearInvalidZoom ends a zoom whose surface went away, as a closed split or an ended overlay does.
    func clearInvalidZoom() -> Bool {
        guard let target = zoom.target, !zoomAvailable(target) else { return false }
        zoom.clear()
        layout()
        titleChanged()
        focus()
        return true
    }

    /// zoomedTerminal is the zoomed surface's terminal while the zoom is on the selected session.
    var zoomedTerminal: NativeTerminal? {
        guard let selected, let surface = zoomSurface(of: selected) else { return nil }
        return zoomTerminal(selected, surface)
    }

    /// leavesZoom is a command that changes what the window lays out, which leaves the zoom before it runs.
    static func leavesZoom(_ command: NativeMenu.Command) -> Bool {
        [.toggleSidebar, .toggleSplit, .toggleHorizontalSplit, .closeSplit, .swapPanes, .focusLeftPane, .focusRightPane,
         .toggleScratch, .toggleOverlay, .dashboard, .closeSession].contains(command)
    }
}

extension NativePane {
    var zoomSurface: TerminalZoomSurface {
        switch self {
        case .primary: .primary
        case .split: .split
        case .scratch: .scratch
        }
    }
}
