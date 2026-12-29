import Foundation
import agtermCore

/// The Mac's surface I/O commands (`ControlServer+SurfaceIO`): copy and select-all on the main pane, paste and text paste
/// into a pane, scrollback search through the window's find bar, and the cursor column.
extension NativeControl {
    /// SearchState is the find bar after a `session.search`: `total` is nil before a query ran, `selected` counts from the
    /// newest match.
    public struct SearchState: Equatable, Sendable {
        public let total: Int?
        public let selected: Int?

        public init(total: Int?, selected: Int?) {
            self.total = total
            self.selected = selected
        }

        /// text is `Session.searchDisplayText`'s counter, nil before a query ran.
        var text: String? {
            guard let total else { return nil }
            guard total > 0 else { return "no matches" }
            guard let selected else { return "\(total) matches" }
            return "\(min(selected, total)) of \(total)"
        }
    }

    public enum SearchStep: Sendable {
        case older, newer
    }

    static func surfaceIO(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        let args = request.args
        switch request.cmd {
        case .sessionCopy:
            return await withSession(request.target, host: host) { id in
                guard let text = host.selection(of: id) else { return failure("session not realized") }
                return text.isEmpty ? failure("no selection") : ControlResponse(ok: true, result: ControlResult(text: text))
            }
        case .sessionSelectAll:
            return await withSession(request.target, host: host) { id in
                host.selectAll(id) ? ControlResponse(ok: true, result: ControlResult(id: id.uuidString)) : failure("session not realized")
            }
        case .sessionPaste:
            return await withInputPane(request, host: host) { id, pane in
                switch await host.paste(into: id, pane: pane) {
                case .pasted: ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                case .noPane: missingPane(pane)
                case .refused(let reason): failure(reason)
                }
            }
        case .sessionPasteText:
            guard let text = args?.text, !text.isEmpty else { return failure("session.paste.text requires text") }
            guard !text.contains("\0") else { return failure("text must not contain a NUL byte") }
            return await withInputPane(request, host: host) { id, named in
                var pane = named
                if let session = host.interactionSession(id) {
                    switch session.paneAddress(token: args?.paneID, pane: named.flatMap { StatusPane(rawValue: $0.rawValue) }) {
                    case .unknownToken(let token): return failure("unknown pane id: \(token)")
                    case .pane(let resolved): pane = resolved.flatMap { NativePane(rawValue: $0.rawValue) }
                    }
                }
                if let refusal = host.inputRefusal(of: id, pane: pane) { return failure(refusal) }
                return host.pasteText(text, into: id, pane: pane) ? ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                    : missingPane(pane)
            }
        case .sessionSearch:
            if let to = args?.to, !["next", "prev", "close"].contains(to) { return failure("session.search --to must be next|prev|close") }
            return await withSession(request.target, host: host) { id in
                if args?.to == "close" {
                    host.closeSearch()
                    return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
                }
                if let error = host.pickController.pendingModalError { return failure(error) }
                if host.zoom.target != nil { return failure("terminal zoom active") }
                host.selectSession(id)
                let step: SearchStep? = args?.to == "next" ? .older : args?.to == "prev" ? .newer : nil
                guard let state = host.search(id, text: args?.text, step: step) else { return failure("session not realized") }
                if args?.text?.isEmpty == true { return ControlResponse(ok: true, result: ControlResult(id: id.uuidString)) }
                return ControlResponse(ok: true, result: ControlResult(text: state.text, count: state.total))
            }
        default:
            return surfaceCursor(request, host: host)
        }
    }

    /// missingPane is `session.type`'s refusal for a pane with no terminal here.
    private static func missingPane(_ pane: NativePane?) -> ControlResponse {
        failure(pane == nil || pane == .primary ? "session not realized" : "no \(pane!.rawValue) pane")
    }

    /// surfaceCursor takes `surface.zoom`'s targets and gates; it reads, so it neither selects nor zooms.
    private static func surfaceCursor(_ request: ControlRequest, host: NativeControlHost) -> ControlResponse {
        let raw = request.target ?? "active"
        let target: TerminalZoomTarget
        if let paneID = request.args?.paneID, !paneID.isEmpty {
            guard raw != "quick", TerminalSurfaceID(rawValue: raw) == nil else { return failure("surface.cursor: --pane-id takes a session target") }
            switch resolve(raw, host: host) {
            case .failure(let refusal): return failure(refusal.message)
            case .success(let id):
                guard let pane = host.interactionSession(id)?.paneRole(forToken: paneID),
                      let surface = TerminalZoomSurface(controlName: pane.rawValue) else { return failure("unknown pane id: \(paneID)") }
                target = .session(id, surface)
            }
        } else if raw == "quick" {
            guard host.quickShown, let column = host.quickCursorColumn else { return failure("surface not available: quick") }
            return ControlResponse(ok: true, result: ControlResult(id: "quick", cursor: ControlCursor(column: column)))
        } else if raw == "active" {
            guard let active = host.zoom.target ?? host.activeZoomTarget else { return failure("no active surface") }
            target = active
        } else {
            guard let id = TerminalSurfaceID(rawValue: raw) else { return failure("invalid surface: \(raw)") }
            guard host.interactionSession(id.sessionID) != nil else { return failure("no such surface: \(raw)") }
            target = .session(id.sessionID, id.surface)
        }
        guard host.zoomAvailable(target) else { return failure("surface not available: \(target.controlID)") }
        guard let column = host.cursorColumn(target) else { return failure("surface not realized") }
        return ControlResponse(ok: true, result: ControlResult(id: target.controlID, cursor: ControlCursor(column: column)))
    }
}
