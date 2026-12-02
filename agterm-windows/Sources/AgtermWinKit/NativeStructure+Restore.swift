import Foundation
import agtermCore

/// `session.restore` on a local session, with the Mac's pane resolution, refusals and mode note
/// (`ControlServer.setSessionRestore`). A server window's rows are refused before this, as on a Mac.
extension NativeStructure {
    public func setSessionRestore(_ target: String?, window: String?, update: ControlSessionRestoreUpdate) -> ControlResponse {
        withSession(target) { id in
            guard let session = store.session(withID: id) else { return failure("no such session: \(target ?? "active")") }
            let pane: StatusPane
            switch session.paneAddress(token: update.paneID, pane: update.pane) {
            case .unknownToken(let token): return failure("unknown pane id: \(token)")
            case .pane(let resolved): pane = resolved ?? .left
            }
            guard pane != .scratch else { return failure("the scratch terminal is never restored") }
            guard pane != .right || session.hasSplit else { return failure("session has no split") }
            let value: String?
            switch update.pin {
            case .pin(let command): value = command
            case .pinNone: value = ""
            case .unpin: value = nil
            }
            // a shell that cannot take the line would start plain at every launch, so it is refused while the caller listens
            if let line = value, !line.isEmpty, let program = session.initialCommand,
               ShellIntegration.commandLine(program, running: line) == nil {
                return failure(Self.unrunnableRestore)
            }
            guard store.setRestoreCommand(value, pane: pane, forSession: id) else {
                return failure("failed to save the restore override, the previous value is still in effect")
            }
            var result = ControlResult(id: id.uuidString, pane: pane.rawValue)
            if update.pin != .unpin, zmx.decision.active != .rerun {
                result.text = "saved for rerun mode; active restore mode is \(zmx.decision.active.rawValue)"
            }
            return ControlResponse(ok: true, result: result)
        }
    }

    public static let unrunnableRestore = "this session's shell cannot run a restore line: PowerShell, a Git Bash or cmd can, "
        + "and cmd only a single line"
}
