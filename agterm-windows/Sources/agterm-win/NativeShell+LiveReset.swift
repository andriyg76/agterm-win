import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// File ▸ Reset Live Sessions… and `zmx.reset`: confirm, quit every window, write the marker after the last window's
/// save, and start the next agterm-win, which waits for this one to exit; that launch consumes the marker before its reap.
extension NativeApp {
    /// outdatedBefore is this launch's `ZmxBuildRecord` cutoff; liveResetPending is the reset confirmed for the quit, and
    /// liveResetLast what this launch's consumption of a marker did.
    static var outdatedBefore: Date? { liveReset.outdatedBefore }
    static var liveResetNotice: NoticeBar.Message? {
        liveReset.last.flatMap(WindowsLiveReset.notificationText).map { NoticeBar.Message(source: "live-reset", text: $0, severity: .error) }
    }

    /// canResetLive is Live configured for the next launch and active in this one; a mode change after confirmation
    /// leaves the next launch unable to consume the marker, so the reset neither arms nor quits.
    static var canResetLive: Bool { LiveReset.menuVisible(configured: settings.general.restoreMode, active: zmx.decision.active) }

    static var liveResetReadback: ControlLiveResetReadback? {
        guard liveReset.pending != nil || liveReset.last != nil else { return nil }
        return ControlLiveResetReadback(pending: liveReset.pending?.targets.count, last: liveReset.last)
    }

    /// consumeLiveReset is the launch half, before the reap, over every window's claims.
    static func consumeLiveReset() {
        liveReset.outdatedBefore = ZmxBuildRecord.launchCutoff(bundledID: WindowsLiveReset.bundledZmxID(executablePath: zmx.executablePath),
                                                               directory: stateDirectory)
        liveReset.last = WindowsLiveReset.consume(LiveResetMarkerStore(directory: stateDirectory),
                                                  live: zmx.decision.requested == .live && zmx.decision.active == .live,
                                                  claims: zmxClaims, client: zmxClient, outdatedBefore: liveReset.outdatedBefore,
                                                  isAlive: processAlive, log: { log($0) })
    }

    static func requestLiveReset(confirm: (LiveReset.Selection) -> Bool) -> WindowsLiveReset.Request {
        let request = WindowsLiveReset.request(live: canResetLive, selection: {
            zmxClient.listSessions().map { WindowsLiveReset.select(claims: zmxClaims, records: $0, outdatedBefore: outdatedBefore) }
        }, confirm: confirm)
        if case .confirmed(let selection) = request { liveReset.pending = selection }
        return request
    }

    /// terminateIfResetPending closes every window without the quit question: an armed reset is the user's confirmed quit.
    static func terminateIfResetPending() {
        guard liveReset.pending != nil, canResetLive else { return }
        quit(confirmed: true)
    }

    /// finishLiveReset runs once the last window has closed and saved.
    static func finishLiveReset() {
        guard let pending = liveReset.pending, canResetLive else { return }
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
        var line = Array(arguments.map(quotedArgument).joined(separator: " ").utf16) + [0]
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

    private static func quotedArgument(_ argument: String) -> String {
        guard argument.isEmpty || argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) else { return argument }
        return "\"" + argument.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// LiveResetState is the app's Live sessions reset: the launch's cutoff, the confirmed set, and the last consumption.
struct LiveResetState {
    var outdatedBefore: Date?
    var pending: LiveReset.Selection?
    var last: LiveReset.Outcome?
}

extension NativeShell {
    var canResetLive: Bool { NativeApp.canResetLive }

    /// resetLiveFromMenu asks first; the selection is armed only once the user confirms, read again then, so the reset
    /// covers what runs when the answer comes.
    func resetLiveFromMenu() {
        var asked: LiveReset.Selection?
        switch NativeApp.requestLiveReset(confirm: { asked = $0; return false }) {
        case .refused(let refusal):
            present(.notice(refusal.userMessage, caption: "Reset Live Sessions"))
        case .cancelled, .confirmed:
            guard let asked else { return }
            let text = WindowsLiveReset.dialogText(asked)
            let dialog = AppDialog(title: text.title, message: text.body,
                                   buttons: [ControlAskButton(id: "reset", label: L10n.t("liveReset.dialog.reset")), ControlAskButton(id: "cancel", label: L10n.t("common.cancel"))],
                                   defaultID: "cancel", cancelID: "cancel", destructiveID: "reset")
            present(dialog) { answer in
                guard answer.buttonID == "reset" else { return }
                if case .confirmed = NativeApp.requestLiveReset(confirm: { _ in true }) { NativeApp.terminateIfResetPending() }
            }
        }
    }

    func resetLiveFromControl() -> ControlResponse {
        WindowsLiveReset.response(NativeApp.requestLiveReset(confirm: { _ in true }))
    }
}
