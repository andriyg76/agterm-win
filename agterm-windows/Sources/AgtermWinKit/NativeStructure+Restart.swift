import Foundation
import agtermCore

/// `session.restart` on a local or server row: the dispatcher validates the arguments and `Session.restartPane` names the
/// pane, as on a Mac (`ControlServer+Restart`); the host replaces the shell. An attached row went to its origin before this.
extension NativeStructure {
    public func restartSessionPane(_ target: String?, window _: String?, options: ControlSessionRestartOptions) async -> ControlResponse {
        guard let host = restarts else { return failure("session.restart is not served here") }
        let id: UUID
        switch NativeControl.resolve(target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let resolved): id = resolved
        }
        let row: Session?
        switch NativeControl.owner(ofSession: id, host: host) {
        case .local: row = host.localStore.session(withID: id)
        case .remote(_, let store): row = store.session(withID: id)
        }
        guard let row else { return failure("no such session: \(target ?? "active")") }
        switch row.restartPane(options) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let pane): return await host.restartSession(id, pane: pane == .right ? .right : .left, command: options.command)
        }
    }
}
