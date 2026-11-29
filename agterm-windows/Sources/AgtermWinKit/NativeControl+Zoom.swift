import Foundation
import agtermCore

/// `surface.zoom` in the Mac's wording: `active` acts on the current zoom when one is up, else on the session's active
/// surface; an explicit `surface:<id>:<kind>` names one, and `quick` names no window surface.
extension NativeControl {
    static func surfaceZoom(_ request: ControlRequest, host: NativeControlHost) -> ControlResponse {
        guard let mode = ControlToggleMode.parse(request.args?.mode, on: "show", off: "hide") else {
            return failure("invalid surface zoom mode: \(request.args?.mode ?? "toggle")")
        }
        let raw = request.target ?? "active"
        let zoom = host.zoom
        if raw == "quick" { return failure("surface not available: quick") }
        let target: TerminalZoomTarget
        if raw == "active" {
            if let current = zoom.target {
                target = current
            } else {
                guard mode != .off else { return ControlResponse(ok: true) }
                guard let active = host.activeZoomTarget else { return failure("no active surface") }
                target = active
            }
        } else {
            guard let id = TerminalSurfaceID(rawValue: raw) else { return failure("invalid surface: \(raw)") }
            guard host.interactionSession(id.sessionID) != nil else { return failure("no such surface: \(raw)") }
            target = .session(id.sessionID, id.surface)
        }
        if mode != .off, zoom.target != target {
            if let error = host.pickController.pendingModalError { return failure(error) }
            guard host.zoomAvailable(target) else { return failure("surface not available: \(target.controlID)") }
        }
        zoom.set(mode, target: target)
        host.zoomChanged()
        return ControlResponse(ok: true, result: ControlResult(id: target.controlID))
    }
}
