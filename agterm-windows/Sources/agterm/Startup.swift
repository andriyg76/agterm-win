import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// Startup is the launch's progress: the banner's line until the first window has painted, and each step's time in the
/// log, so a slow start says where it waited.
@MainActor
enum Startup {
    /// began is set by showBanner, the launch's first call; a static `let` would start at its first read instead.
    private static var began = Date()
    private static var step: (name: String, since: Date)?
    private static var bannerShown = false

    static func showBanner() {
        began = Date()
        bannerShown = true
        nt_splash_show()
    }

    /// phase ends the running step in the log and names the next one on the banner.
    /// `key` names the step's text: the log keeps its English.
    static func phase(_ key: String) {
        finishStep()
        step = (L10n.english(key), Date())
        if bannerShown { nt_splash_status(Array(L10n.t("startup.step", ["step": L10n.t(key)]).utf16) + [0]) }
    }

    /// windowShown closes the banner once a window has painted; later calls only log.
    static func windowShown() {
        finishStep()
        step = nil
        guard bannerShown else { return }
        bannerShown = false
        nt_splash_close()
        log("startup: first window shown after \(milliseconds(since: began)) ms")
    }

    /// abandon closes the banner of a launch that stops before any window.
    static func abandon() {
        guard bannerShown else { return }
        bannerShown = false
        nt_splash_close()
    }

    /// finished ends the launch's last step once every window's sessions have started.
    static func finished() {
        finishStep()
        step = nil
        log("startup: done after \(milliseconds(since: began)) ms")
    }

    private static func finishStep() {
        guard let step else { return }
        log("startup: \(step.name) took \(milliseconds(since: step.since)) ms")
    }

    private static func milliseconds(since date: Date) -> Int { Int(Date().timeIntervalSince(date) * 1000) }

    // MARK: cursor

    /// background is true while launch work runs off the main thread: the app's windows show the arrow with an hourglass.
    static var background = false

    /// blocking runs `work` on the main thread with the wait cursor, which stays up while no message is handled.
    static func blocking<T>(_ work: () -> T) -> T {
        let previous = SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32514))) // IDC_WAIT
        defer {
            SetCursor(previous)
            refreshCursor()
        }
        return work()
    }

    /// cursor is what a window answers WM_SETCURSOR with over its client area while the launch is not finished.
    static func cursor() -> HCURSOR? {
        background ? LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32650)) : nil // IDC_APPSTARTING
    }

    /// refreshCursor has the window under the pointer choose its cursor again.
    static func refreshCursor() {
        var point = POINT()
        guard GetCursorPos(&point) else { return }
        SetCursorPos(point.x, point.y)
    }
}
