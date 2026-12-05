import Foundation
import agtermCore

/// `session.background`, with the Mac's `setSessionBackground` checks; the window draws what the store then holds
/// (`NativeControlHost.backgroundChanged`). A server session's spec is this window's view state, as on a Mac.
extension NativeStructure {
    public func setSessionBackground(_ target: String?, window: String?, options: ControlSessionBackgroundOptions) -> ControlResponse {
        if let watermark = options.watermark, watermark.kind == .image {
            let path = watermark.imagePath ?? ""
            guard ["png", "jpg", "jpeg"].contains((path as NSString).pathExtension.lowercased()) else {
                return ControlResponse(ok: false, error: "unsupported image (PNG or JPEG only): \(path)")
            }
            guard FileManager.default.fileExists(atPath: path) else { return ControlResponse(ok: false, error: "no such image file: \(path)") }
        }
        guard let host = huds else { return ControlResponse(ok: false, error: "session.background is not served here") }
        switch NativeControl.resolve(target, host: host) {
        case .failure(let refusal):
            return ControlResponse(ok: false, error: refusal.message)
        case .success(let id):
            guard let store = host.hudStore(id), let session = store.session(withID: id) else {
                return ControlResponse(ok: false, error: "no such session")
            }
            if options.pane == .right, !session.hasSplit { return ControlResponse(ok: false, error: "session has no split pane") }
            if options.pane == .scratch, !host.hasScratch(id) { return ControlResponse(ok: false, error: "session has no scratch terminal") }
            if store.setBackgroundWatermark(options.watermark, forSession: id, pane: options.pane) { host.backgroundChanged(id) }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}
