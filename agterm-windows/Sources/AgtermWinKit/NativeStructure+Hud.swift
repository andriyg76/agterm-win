import Foundation
import agtermCore

/// The `session.hud.*` requirements, as agterm-server answers them: the store's slot holds the spec alone, and the
/// window draws, measures and times out the panel (`NativeControlHost.hudChanged`).
extension NativeStructure {
    static let hudCommands: Set<Command> = [.sessionHudOpen, .sessionHudUpdate, .sessionHudClose]

    public func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        openHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    public func openHud(_ target: String?, window: String?, spec: HudSpec, placement: ControlHudPlacement) -> ControlResponse {
        withHudSession(target) { host, store, session in
            if session.overlayHidden { return Self.hudFailure(OverlayVisibilityError.hidden) }
            switch session.panePlacement(placement.pane, paneID: placement.paneID, requireVisible: true, invalidPaneError: Self.hudPaneError) {
            case .rejected(let response):
                return response
            case .resolved(let identity, _):
                guard store.openHeadlessHud(session.id, spec: spec, paneIdentity: identity) else { return Self.hudFailure("overlay already open") }
                host.hudChanged(session.id, rearm: true)
                return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
            }
        }
    }

    public func updateHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        updateHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    public func updateHud(_ target: String?, window: String?, spec: HudSpec, placement: ControlHudPlacement) -> ControlResponse {
        withHudSession(target) { host, store, session in
            guard session.hudActive else { return Self.hudFailure(OverlayHudError.noHud) }
            switch session.panePlacement(placement.pane, paneID: placement.paneID, requireVisible: false, invalidPaneError: Self.hudPaneError) {
            case .rejected(let response):
                return response
            case .resolved(let identity, _):
                guard store.updateHeadlessHud(session.id, spec: spec, paneIdentity: identity) else { return Self.hudFailure(OverlayHudError.noHud) }
                host.hudChanged(session.id, rearm: true)
                return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
            }
        }
    }

    public func closeHud(_ target: String?, window: String?) -> ControlResponse {
        withHudSession(target) { host, store, session in
            guard store.closeHud(session.id) else { return Self.hudFailure(OverlayHudError.noHud) }
            host.hudChanged(session.id, rearm: false)
            return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
        }
    }

    private static let hudPaneError = "hud pane must be left or right"

    private static func hudFailure(_ message: String) -> ControlResponse { ControlResponse(ok: false, error: message) }

    /// withHudSession resolves `target` across the local window and the connected catalogs, as every session command here.
    private func withHudSession(_ target: String?, _ body: (NativeControlHost, AppStore, Session) -> ControlResponse) -> ControlResponse {
        guard let host = huds else { return Self.hudFailure("session.hud is not served here") }
        switch NativeControl.resolve(target, host: host) {
        case .failure(let refusal):
            return Self.hudFailure(refusal.message)
        case .success(let id):
            if host.isServerSession(id), !host.isConnectedServerSession(id) { return Self.hudFailure(NativeOverlay.serverDisconnectedRefusal) }
            guard let store = host.hudStore(id), let session = store.session(withID: id) else {
                return Self.hudFailure("no such session: \(id.uuidString)")
            }
            return body(host, store, session)
        }
    }
}
