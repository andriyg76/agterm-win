import Foundation
import agtermCore

/// `session.restore`, `restore.capture` and `restore.clear` on agterm-server, which replays them when a pane's daemon is
/// gone at start or an ended session restarts (`ServerRestore`). There is no launch mode: the server is always Live.
extension ServerActions {
    public func setSessionRestore(_ target: String?, window: String?, update: ControlSessionRestoreUpdate) -> ControlResponse {
        withSession(target, window: window) { session in
            let pane: StatusPane
            switch session.paneAddress(token: update.paneID, pane: update.pane) {
            case .unknownToken(let token): return ControlResponse(ok: false, error: "unknown pane id: \(token)")
            case .pane(let resolved): pane = resolved ?? .left
            }
            guard pane != .scratch else { return ControlResponse(ok: false, error: "the scratch terminal is never restored") }
            guard pane != .right || session.hasSplit else { return ControlResponse(ok: false, error: "session has no split") }
            let value: String? = switch update.pin {
            case .pin(let command): command
            case .pinNone: ""
            case .unpin: nil
            }
            guard store.setRestoreCommand(value, pane: pane, forSession: session.id) else {
                return ControlResponse(ok: false, error: "failed to save the restore override, the previous value is still in effect")
            }
            return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString, pane: pane.rawValue))
        }
    }

    public func captureRestoreCommands() -> ControlResponse {
        let captured = captureForegrounds()
        let panes = "\(captured) pane\(captured == 1 ? "" : "s")"
        guard store.saveChecked() else {
            return ControlResponse(ok: false, error: "captured \(panes) but the catalog's save failed; it keeps the argv in memory until it saves")
        }
        var result = ControlResult(count: captured)
        result.text = "captured \(panes)"
        return ControlResponse(ok: true, result: result)
    }

    /// clearRestoreCommands drops every capture; the next periodic capture records the programs still running.
    public func clearRestoreCommands() -> ControlResponse {
        for session in store.workspaces.flatMap(\.sessions) { session.clearCapturedForegroundCommands() }
        guard store.saveChecked() else {
            return ControlResponse(ok: false, error: "cleared every pane but the catalog's save failed; it keeps its captured commands on disk until it saves")
        }
        return ControlResponse(ok: true)
    }

    /// captureForegrounds captures every live pane through one `/proc` scan, answering how many hold a program.
    @discardableResult
    func captureForegrounds() -> Int {
        guard let leaders = panes.daemonShells() else { return 0 }
        return ServerRestore.captureAll(store: store, panes: panes, leaders: leaders, observe: replayObservation).programs
    }

    /// restoreProgram is what `pane` of `session` runs when its daemon is started again.
    func restoreProgram(_ session: Session, pane: StatusPane) -> ServerShell.Program {
        ServerRestore.program(for: session, pane: pane, shell: (panes.shellPath as NSString).lastPathComponent, denylist: panes.restoreDenylist())
    }
}
