import Foundation
import agtermCore

/// `session.restore`, `window.remote.dismiss` and `window.remote.reconnect`, which act on what a launch restores and on a server window's marks.
extension NativeControl {
    /// restore pins a local pane's next launch, and a server window's pane on its server, which replays it when the
    /// pane's daemon is gone.
    static func restore(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        var routed = request
        switch destination(&routed, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(.remote(_, let store)):
            guard let id = routed.target.flatMap(UUID.init(uuidString:)), let actions = store.remoteActions else {
                return failure("remote window is not connected")
            }
            return await actions.restore(id, args: routed.args)
        case .success(.local): return await NativeZmx.dispatch(routed, context: host.zmxContext)
        }
    }

    /// dismissRemoteUnknown drops a server window's marks for actions whose outcome it could not learn, undoing and
    /// resending nothing; the session nodes' `pending` is the read-back.
    static func dismissRemoteUnknown(_ target: String?, host: NativeControlHost) -> ControlResponse {
        switch window(target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(nil): return failure("window.remote.dismiss acts only on a remote window")
        case .success(let remote?):
            guard let actions = host.remoteStore(remote)?.remoteActions else { return failure("remote window is not connected") }
            let count = actions.unknownCount
            actions.dismissUnknown()
            return ControlResponse(ok: true, result: ControlResult(text: "\(count) dismissed"))
        }
    }

    /// reconnectRemoteWindow is `window.remote.reconnect`: `target` is the window, the active one when nil.
    static func reconnectRemoteWindow(_ target: String?, host: NativeControlHost) -> ControlResponse {
        switch window(target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(nil): return failure("window.remote.reconnect acts only on a remote window")
        case .success(let remote?):
            if let refusal = host.reconnectRemoteWindow(remote) { return failure(refusal) }
            return ControlResponse(ok: true)
        }
    }
}
