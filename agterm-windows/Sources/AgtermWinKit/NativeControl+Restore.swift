import Foundation
import agtermCore

/// `session.restore` and `window.remote.dismiss`, which act on what a launch restores and on a server window's marks.
extension NativeControl {
    /// restore pins a local pane's next launch; a server window's row is refused as on a Mac, whose server keeps it running.
    static func restore(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        var routed = request
        switch destination(&routed, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(.remote): return failure("agterm-server keeps every pane running")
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
}
