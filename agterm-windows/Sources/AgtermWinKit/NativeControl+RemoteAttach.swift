import Foundation
import agtermCore

/// `zmx tree HOST` and `zmx attach [--companions] HOST ID` go through agtermCore's dispatcher, which validates them as on
/// macOS, to the local window: an attached row is a local row whose panes run `zmx attach` on the host. A remote window's
/// sessions come from its server, so an attach into one is refused.
extension NativeControl {
    static func remoteZmx(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse? {
        let attach = request.cmd == .zmxAttach || request.cmd == .zmxAttachGroup
        let named = request.args?.host.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        guard attach || (request.cmd == .zmxTree && named) else { return nil }
        var routed = request
        if attach {
            switch window(request.args?.window, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(.some): return failure("\(request.cmd.rawValue) attaches into a local window; a remote window's sessions come from its server")
            case .success(nil): routed.args?.window = nil
            }
        }
        return await ControlDispatcher(actions: NativeStructure(store: host.localStore, attach: host)).dispatch(routed)
            ?? failure("\(request.cmd.rawValue) is not supported on Windows")
    }
}
