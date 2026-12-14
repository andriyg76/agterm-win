import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

// the window procedure finds the panel here while it exists
private nonisolated(unsafe) var panel: QuickWindow?

/// QuickWindow is the quick terminal: one throwaway shell for the whole app in a borderless topmost panel on the monitor
/// under the pointer. Losing the keyboard hides a panel a person summoned; one `quick show` pinned stays. Hiding keeps
/// the shell; its exit drops it, and the next show starts a fresh one.
@MainActor
final class QuickWindow {
    private(set) var window: HWND?
    private(set) var terminal: NativeTerminal?
    private var pinned = false
    /// terminalDPI is the DPI the terminal was last given.
    private var terminalDPI: UInt32 = 0
    /// resignedAt is when losing the keyboard last hid the panel: a click on a button that toggles it lands right after.
    private(set) var resignedAt = Date.distantPast
    private let points: () -> Float
    /// sizePercent is Settings ▸ Interface's share of the screen, nil for the built-in size; a show reads it.
    private let sizePercent: () -> Int?
    /// configure wires a new terminal as the window's are, and start runs its shell.
    private let configure: (NativeTerminal) -> Void
    private let start: (NativeTerminal) -> Void
    var onVisibility: (() -> Void)?

    init(points: @escaping () -> Float, sizePercent: @escaping () -> Int?, configure: @escaping (NativeTerminal) -> Void,
         start: @escaping (NativeTerminal) -> Void) {
        self.points = points
        self.sizePercent = sizePercent
        self.configure = configure
        self.start = start
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-quick".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = quickWindowProcedure
            windowClass.hInstance = instance
            windowClass.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512)) // IDC_ARROW
            windowClass.hbrBackground = CreateSolidBrush(0x808080)
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        window = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW) | DWORD(WS_EX_TOPMOST), className, Array("Quick Terminal".utf16) + [0],
                                 DWORD(WS_POPUP) | DWORD(WS_CLIPCHILDREN), 0, 0, 800, 500, nil, nil, instance, nil)
        panel = self
        if let window { nt_dark_title_bar(UnsafeMutableRawPointer(window), ChromePalette.recompute(theme: NativeTerminal.theme).isDark ? 1 : 0) }
    }

    var shown: Bool { window.map { IsWindowVisible($0) } ?? false }

    /// show puts the panel on the pointer's monitor and gives it the keyboard; `pinned` keeps it there when it loses it.
    func show(pinned: Bool) {
        guard let window else { return }
        self.pinned = pinned
        var pointer = POINT()
        GetCursorPos(&pointer)
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        GetMonitorInfoW(MonitorFromPoint(pointer, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor)
        // the panel's own DPI is still the monitor it was last on, so the size comes from the one it is moving to
        let frame = self.frame(work: monitor.rcWork, dpi: nt_monitor_dpi(pointer.x, pointer.y))
        let wasShown = shown
        SetWindowPos(window, HWND(bitPattern: -1), frame.x, frame.y, frame.width, frame.height, UINT(SWP_SHOWWINDOW)) // HWND_TOPMOST
        if terminal == nil {
            let made = NativeTerminal(parent: window, points: points())
            configure(made)
            made.onExit = { [unowned self] _ in shellExited() }
            terminal = made
            terminalDPI = 0
            syncDPI()
            start(made)
        } else {
            syncDPI()
        }
        SetForegroundWindow(window)
        SetFocus(terminal?.window)
        if !wasShown { onVisibility?() }
    }

    func hide() {
        guard shown else { return }
        pinned = false
        ShowWindow(window, SW_HIDE)
        onVisibility?()
    }

    private func frame(work: RECT, dpi: UInt32) -> NativeOverlay.Rect {
        QuickPanel.frame(work: .init(x: work.left, y: work.top, width: work.right - work.left, height: work.bottom - work.top), dpi: dpi,
                         sizePercent: sizePercent())
    }

    /// syncDPI gives the terminal the panel's DPI, which a show onto another monitor or a scale change moves.
    private func syncDPI() {
        guard let window, let terminal else { return }
        let dpi = GetDpiForWindow(window)
        if dpi != terminalDPI {
            terminalDPI = dpi
            terminal.setDPI(dpi)
        }
        layout()
    }

    /// dpiChanged refits the panel to its monitor at the new scale; the suggested rectangle would keep the old one's
    /// proportions.
    fileprivate func dpiChanged(_ dpi: UInt32) {
        guard let window else { return }
        var monitor = MONITORINFO()
        monitor.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        if GetMonitorInfoW(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONEAREST)), &monitor) {
            let frame = self.frame(work: monitor.rcWork, dpi: dpi)
            SetWindowPos(window, nil, frame.x, frame.y, frame.width, frame.height, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
        }
        syncDPI()
    }

    fileprivate func layout() {
        var client = RECT()
        GetClientRect(window, &client)
        // a one-pixel edge in the class's grey marks the panel off whatever is behind it
        terminal?.move(x: 1, y: 1, width: max(client.right - 2, 1), height: max(client.bottom - 2, 1))
    }

    fileprivate func deactivated() {
        guard shown, !pinned else { return }
        resignedAt = Date()
        hide()
    }

    fileprivate func focus() { SetFocus(terminal?.window) }

    private func shellExited() {
        let ended = terminal
        terminal = nil
        hide()
        // after the exit message that reported it has returned
        DispatchQueue.main.async { if let window = ended?.window { DestroyWindow(window) } }
    }
}

private let quickWindowProcedure: WNDPROC = { window, message, wParam, lParam in
    MainActor.assumeIsolated {
        guard let panel, panel.window == window else { return DefWindowProcW(window, message, wParam, lParam) }
        switch message {
        case UINT(WM_SIZE):
            panel.layout()
            return 0
        case UINT(WM_DPICHANGED):
            panel.dpiChanged(UInt32(wParam >> 16 & 0xFFFF))
            return 0
        case UINT(WM_ACTIVATE):
            if wParam & 0xFFFF == WPARAM(WA_INACTIVE) { panel.deactivated() }
            return DefWindowProcW(window, message, wParam, lParam)
        case UINT(WM_SETFOCUS):
            panel.focus()
            return 0
        case UINT(WM_CLOSE):
            panel.hide()
            return 0
        default:
            return DefWindowProcW(window, message, wParam, lParam)
        }
    }
}
