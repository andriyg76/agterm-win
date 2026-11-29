import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// File ▸ Reset Live Sessions… and `zmx.reset`: confirm, quit, write the marker after the exit save, and start the next
/// agterm-win, which waits for this one to exit; that launch consumes the marker before its reap.
extension NativeShell {
    /// canResetLive is Live configured for the next launch and active in this one; a mode change after confirmation
    /// leaves the next launch unable to consume the marker, so the reset neither arms nor quits.
    var canResetLive: Bool { LiveReset.menuVisible(configured: settings.general.restoreMode, active: zmx.decision.active) }

    var liveResetReadback: ControlLiveResetReadback? {
        guard liveResetPending != nil || liveResetLast != nil else { return nil }
        return ControlLiveResetReadback(pending: liveResetPending?.targets.count, last: liveResetLast)
    }

    func resetLiveFromMenu() {
        switch requestLiveReset(confirm: confirmLiveReset) {
        case .refused(let refusal):
            MessageBoxW(window, Array(refusal.userMessage.utf16) + [0], Array("Reset Live Sessions".utf16) + [0], UINT(MB_OK | MB_ICONINFORMATION))
        case .cancelled: break
        case .confirmed: terminateIfResetPending()
        }
    }

    func resetLiveFromControl() -> ControlResponse {
        WindowsLiveReset.response(requestLiveReset(confirm: { _ in true }))
    }

    /// terminateIfResetPending quits without the quit question: an armed reset is the user's confirmed quit.
    func terminateIfResetPending() {
        guard liveResetPending != nil, canResetLive else { return }
        DestroyWindow(window)
    }

    /// finishLiveReset runs last in `closing`, after the save it must follow.
    func finishLiveReset() {
        guard let pending = liveResetPending, canResetLive else { return }
        do {
            try LiveResetMarkerStore(directory: stateDirectory).write(LiveReset.Marker(targets: pending.targets))
        } catch {
            log("live reset: writing the marker failed: \(error)")
            return
        }
        let exe = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
        var kept: [String] = []
        var rest = CommandLine.arguments.dropFirst()[...]
        while let argument = rest.popFirst() {
            if argument == "--after-reset" { _ = rest.popFirst() } else { kept.append(argument) }
        }
        let arguments = [exe] + kept + ["--after-reset", String(GetCurrentProcessId())]
        var line = Array(arguments.map(Self.quotedArgument).joined(separator: " ").utf16) + [0]
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        guard CreateProcessW(nil, &line, nil, nil, false, 0, nil, nil, &startup, &info) else {
            log("live reset: relaunching failed: error \(GetLastError())")
            return
        }
        CloseHandle(info.hThread)
        CloseHandle(info.hProcess)
        log("live reset: \(pending.targets.count) panes armed; relaunching as pid \(info.dwProcessId)")
    }

    static func processAlive(_ pid: Int32) -> Bool {
        guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid)) else { return false }
        defer { CloseHandle(process) }
        return WaitForSingleObject(process, 0) == DWORD(WAIT_TIMEOUT)
    }

    private func requestLiveReset(confirm: (LiveReset.Selection) -> Bool) -> WindowsLiveReset.Request {
        let request = WindowsLiveReset.request(live: canResetLive, selection: {
            zmxClient.listSessions().map { WindowsLiveReset.select(claims: NativeZmx.claims(localStore), records: $0, outdatedBefore: outdatedBefore) }
        }, confirm: confirm)
        if case .confirmed(let selection) = request { liveResetPending = selection }
        return request
    }

    private func confirmLiveReset(_ selection: LiveReset.Selection) -> Bool {
        let text = WindowsLiveReset.dialogText(selection)
        let titles = [Array("Reset".utf16) + [0], Array("Cancel".utf16) + [0]]
        let picked = withWideStrings(titles) {
            nt_ask_choice(UnsafeMutableRawPointer(window), Array("agterm".utf16) + [0], Array(text.title.utf16) + [0],
                          Array(text.body.utf16) + [0], $0, Int32(titles.count))
        }
        return picked == 0
    }

    private static func quotedArgument(_ argument: String) -> String {
        guard argument.isEmpty || argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) else { return argument }
        return "\"" + argument.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
