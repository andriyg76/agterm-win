import Foundation
import agtermCore

extension NativeControl {
    /// openPresentation answers `zmx.present` over the local windows' stores as agterm-server's `openPresentation` does;
    /// the stream starts once this reply is on the wire.
    @MainActor
    public static func openPresentation(_ target: String?, in stores: [AppStore]) -> ControlResponse {
        guard let target, !target.isEmpty else { return ControlResponse(ok: false, error: "zmx.present requires a session") }
        // a session in its undo grace keeps its stream, and one removed for good is answered `ended` on it
        if let id = UUID(uuidString: target), !stores.contains(where: { $0.session(withID: id) != nil }),
           stores.contains(where: { $0.pendingCloseSession(withID: id) != nil }) || PresentationEnds.shared.contains(id) {
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
        let sessions = stores.flatMap { $0.workspaces.flatMap(\.sessions) }
        switch ControlResolve.resolve(target, candidates: sessions.map(\.id), active: nil) {
        case .ambiguous(let hits):
            return ControlResponse(ok: false, error: ControlResolve.ambiguousMessage(noun: "session", target: target, hits: hits))
        case .notFound:
            return ControlResponse(ok: false, error: ControlResolve.notFoundMessage(noun: "session", target: target))
        case .resolved(let id):
            guard let session = sessions.first(where: { $0.id == id }),
                  session.allPanesBackedByZmx || session.scratchDaemon != nil || session.content == .page else {
                return ControlResponse(ok: false, error: "session is not live-backed, so nothing can be attached to it")
            }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}
