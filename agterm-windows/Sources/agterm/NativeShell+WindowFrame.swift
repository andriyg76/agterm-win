import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// The window's frame as `window.resize`, `window.move`, `window.zoom` and `window.minimize` drive it and `window.list`
/// reads it back (`WindowFrames` holds the arithmetic).
extension NativeShell {
    static var monitors: [WindowFrames.Monitor] {
        var list = [nt_monitor](repeating: nt_monitor(), count: 16)
        let count = Int(nt_monitors(&list, Int32(list.count)))
        return list.prefix(min(count, list.count)).map { monitor in
            WindowFrames.Monitor(frame: .init(left: Int(monitor.left), top: Int(monitor.top), right: Int(monitor.right), bottom: Int(monitor.bottom)),
                                 work: .init(left: Int(monitor.work_left), top: Int(monitor.work_top),
                                             right: Int(monitor.work_right), bottom: Int(monitor.work_bottom)),
                                 scale: Double(monitor.dpi) / 96)
        }
    }

    var windowMaximized: Bool { window.map { IsZoomed($0) } ?? false }

    var windowMinimized: Bool { window.map { IsIconic($0) } ?? false }

    /// geometry is where the window is, or for a minimized one where it comes back to, as a Mac reports it.
    var geometry: ControlWindowFrame? {
        guard let rect = frameRect, let found = monitor(of: rect) else { return nil }
        return WindowFrames.frame(rect, display: found.display, monitor: found.monitor)
    }

    /// resizeWindow answers the size it applied in points, nil for a full-screen window, whose frame is its monitor's.
    func resizeWindow(width: Int, height: Int) -> (width: Int, height: Int)? {
        guard !fullscreen, let rect = frameRect, let found = monitor(of: rect) else { return nil }
        let minimum = WindowGeometry.Size(width: Double(GetSystemMetrics(SM_CXMINTRACK)) / found.monitor.scale,
                                          height: Double(GetSystemMetrics(SM_CYMINTRACK)) / found.monitor.scale)
        let resized = WindowFrames.resized(rect, width: width, height: height, minimum: minimum, monitor: found.monitor)
        place(resized)
        let applied = WindowFrames.frame(resized, display: found.display, monitor: found.monitor)
        return (applied.width, applied.height)
    }

    /// moveWindow is false for a full-screen window; `display` is in range, which the caller checked.
    func moveWindow(x: Int, y: Int, display: Int?) -> Bool {
        guard !fullscreen, let rect = frameRect else { return false }
        let monitors = Self.monitors
        guard let target = display.map({ monitors[$0] }) ?? monitor(of: rect)?.monitor else { return false }
        place(WindowFrames.moved(rect, x: x, y: y, monitor: target))
        return true
    }

    /// toggleMaximized is `window.zoom`: maximized to the work area and back, never full screen.
    func toggleMaximized() {
        guard let window else { return }
        ShowWindow(window, windowMaximized ? SW_RESTORE : SW_MAXIMIZE)
    }

    /// setMinimized restores without activating, as a Mac's deminiaturize leaves the window unkeyed.
    func setMinimized(_ on: Bool) {
        guard let window, on != windowMinimized else { return }
        if on { ShowWindow(window, SW_MINIMIZE); return }
        let toMaximized = windowPlacement.map { $0.flags & UINT(WPF_RESTORETOMAXIMIZED) != 0 } == true
        ShowWindow(window, toMaximized ? SW_SHOWMAXIMIZED : SW_SHOWNOACTIVATE)
    }

    private var windowPlacement: WINDOWPLACEMENT? {
        guard let window else { return nil }
        var placement = WINDOWPLACEMENT()
        placement.length = UINT(MemoryLayout<WINDOWPLACEMENT>.size)
        return GetWindowPlacement(window, &placement) ? placement : nil
    }

    /// frameRect is the window's screen rectangle, a minimized or maximized window's restore rectangle when minimized.
    private var frameRect: WindowFrames.Rect? {
        guard let window else { return nil }
        if windowMinimized, let placement = windowPlacement {
            let offset = Self.workspaceOffset
            let normal = placement.rcNormalPosition
            return .init(left: Int(normal.left) + offset.x, top: Int(normal.top) + offset.y,
                         right: Int(normal.right) + offset.x, bottom: Int(normal.bottom) + offset.y)
        }
        var rect = RECT()
        guard GetWindowRect(window, &rect) else { return nil }
        return .init(left: Int(rect.left), top: Int(rect.top), right: Int(rect.right), bottom: Int(rect.bottom))
    }

    /// place puts the window at `rect`: a minimized one stays minimized with that restore rectangle, and a maximized one
    /// comes out of it, as a frame set on a Mac's zoomed window unzooms it.
    private func place(_ rect: WindowFrames.Rect) {
        guard let window else { return }
        if windowMinimized || windowMaximized, var placement = windowPlacement {
            let offset = Self.workspaceOffset
            placement.rcNormalPosition = RECT(left: Int32(rect.left - offset.x), top: Int32(rect.top - offset.y),
                                              right: Int32(rect.right - offset.x), bottom: Int32(rect.bottom - offset.y))
            placement.showCmd = UINT(windowMinimized ? SW_SHOWMINNOACTIVE : SW_SHOWNOACTIVATE)
            placement.flags &= ~UINT(WPF_RESTORETOMAXIMIZED)
            SetWindowPlacement(window, &placement)
            return
        }
        SetWindowPos(window, nil, Int32(rect.left), Int32(rect.top), Int32(rect.right - rect.left), Int32(rect.bottom - rect.top),
                     UINT(SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_NOACTIVATE))
    }

    private func monitor(of rect: WindowFrames.Rect) -> (display: Int, monitor: WindowFrames.Monitor)? {
        let monitors = Self.monitors
        guard let display = WindowFrames.display(of: rect, among: monitors) ?? (monitors.isEmpty ? nil : 0) else { return nil }
        return (display, monitors[display])
    }

    /// workspaceOffset turns `WINDOWPLACEMENT`'s workspace coordinates, which start at the primary monitor's work area,
    /// into screen coordinates.
    private static var workspaceOffset: (x: Int, y: Int) {
        guard let primary = monitors.first else { return (0, 0) }
        return (primary.work.left - primary.frame.left, primary.work.top - primary.frame.top)
    }
}
