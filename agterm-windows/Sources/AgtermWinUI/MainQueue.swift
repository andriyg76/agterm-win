import Foundation
import WinSDK
import agtermCore

@_silgen_name("_dispatch_get_main_queue_handle_4CF") private func mainQueueHandle() -> HANDLE?
@_silgen_name("_dispatch_main_queue_callback_4CF") private func drainMainQueue(_ message: UnsafeMutableRawPointer?)

/// MainQueue drains Swift's main actor, the main dispatch queue, which on Windows only a loop calling libdispatch's
/// CoreFoundation hooks drains. A thread waits on the queue's handle and posts to a message-only window whose procedure
/// drains it, so every modal loop (message boxes, task dialogs, menus, moving or sizing a window) runs main-actor work
/// too, the control socket's requests included (#354). agterm and agterm-server's tray icon both start it (#948).
public enum MainQueue {
    /// log is where `start` reports a failure: the program's own log.
    public static var log: (LogLevel, String) -> Void = { _, _ in }
    private static let drainMessage = UINT(WM_APP + 1)
    private static let modalMessage = UINT(WM_APP + 2)
    private static let drained = CreateEventW(nil, false, false, nil)
    private nonisolated(unsafe) static var window: HWND?
    private nonisolated(unsafe) static var draining = false
    private nonisolated(unsafe) static var modals: [() -> Void] = []

    /// start runs on the main thread before anything is queued there; the app's message loop then only dispatches.
    public static func start() {
        let instance = GetModuleHandleW(nil)
        let className = Array("agterm-main-queue".utf16) + [0]
        className.withUnsafeBufferPointer { name in
            var windowClass = WNDCLASSEXW()
            windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
            windowClass.lpfnWndProc = { window, message, wParam, lParam in
                switch message {
                case MainQueue.drainMessage:
                    // set first: work drained here may open a modal loop, which must keep receiving drains
                    SetEvent(MainQueue.drained)
                    MainQueue.draining = true
                    drainMainQueue(nil)
                    MainQueue.draining = false
                case MainQueue.modalMessage:
                    if !MainQueue.modals.isEmpty { MainQueue.modals.removeFirst()() }
                default:
                    return DefWindowProcW(window, message, wParam, lParam)
                }
                return 0
            }
            windowClass.hInstance = instance
            windowClass.lpszClassName = name.baseAddress
            RegisterClassExW(&windowClass)
        }
        // HWND_MESSAGE: a window with no surface, which receives what is posted to it
        window = CreateWindowExW(0, className, nil, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, instance, nil)
        guard let window, let handle = mainQueueHandle() else {
            log(.error, "main queue: no drain window (\(GetLastError())); main-actor work stops")
            return
        }
        Thread.detachNewThread {
            while WaitForSingleObject(handle, INFINITE) == WAIT_OBJECT_0 {
                while !PostMessageW(window, drainMessage, 0, 0) { Sleep(10) }
                WaitForSingleObject(drained, INFINITE)
            }
        }
    }

    /// modal runs `body`, which opens a modal loop, outside a drain: libdispatch skips a drain nested in another, so a
    /// dialog opened from main-actor work would stop it until answered.
    public static func modal(_ body: @escaping () -> Void) {
        guard draining else { return body() }
        modals.append(body)
        PostMessageW(window, modalMessage, 0, 0)
    }
}
