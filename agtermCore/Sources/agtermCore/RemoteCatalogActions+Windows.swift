import Foundation

extension ControlSessionStatusUpdate {
    /// words are `session status`'s flags, each value joined to its flag.
    var words: [String] {
        (blink == true ? ["--blink"] : []) + (autoReset == true ? ["--auto-reset"] : []) + (ifIdle ? ["--if-idle"] : [])
            + [("--sound", sound), ("--color", color), ("--shape", shape?.rawValue), ("--pane", pane?.rawValue), ("--pane-id", paneID)]
            .compactMap { flag, value in value.map { flag + "=" + $0 } }
    }
}

/// agterm-win's plain requests to a remote window's server.
extension RemoteCatalogActions {
    /// setStatus sets session `id`'s agent status where the session runs; the catalog brings it back to this window.
    /// It goes as a plain request: a repeated status is harmless, and every server serves `session status`.
    public func setStatus(_ id: UUID, _ update: ControlSessionStatusUpdate) async -> ControlResponse {
        await request(["session", "status", update.status.rawValue] + update.words + ["--target", id.uuidString])
    }

    /// restore pins one pane of row `id` where the session runs, with `session.restore`'s own checks, the pane named by role
    /// since the server knows only its own pane tokens. A plain request: a repeated pin is harmless.
    public func restore(_ id: UUID, args: ControlArgs?) async -> ControlResponse {
        let update: ControlSessionRestoreUpdate
        switch ControlDispatcher.restoreUpdate(args) {
        case .failure(let rejection): return ControlResponse(ok: false, error: rejection.message)
        case .success(let parsed): update = parsed
        }
        guard let row = mirror.store?.session(withID: id) else { return ControlResponse(ok: false, error: "no such session") }
        let pane: StatusPane
        switch row.paneAddress(token: update.paneID, pane: update.pane) {
        case .unknownToken(let token): return ControlResponse(ok: false, error: "unknown pane id: \(token)")
        case .pane(let resolved): pane = resolved ?? .left
        }
        guard pane != .scratch else { return ControlResponse(ok: false, error: "the scratch terminal is never restored") }
        let words = ["session", "restore", "--target", id.uuidString, "--pane", pane.rawValue]
        switch update.pin {
        case .pin(let command): return await request(words, operands: [command])
        case .pinNone: return await request(words + ["--none"])
        case .unpin: return await request(words + ["--clear"])
        }
    }

    /// setWindowTint tints the server's window as a plain request: agterm-server takes no operation id for
    /// `window tint`, and a repeated tint is harmless. The catalog brings the tint back to every viewer.
    public func setWindowTint(_ update: ControlTintUpdate) async -> ControlResponse {
        await request(RemoteOperation.setWindowTint(update).words)
    }

    /// setProgress writes session `id`'s progress bar where the session runs; the server's presentation stream mirrors
    /// it back here. Like `setStatus` it goes as a plain request: a repeated write only extends the bar.
    public func setProgress(_ id: UUID, _ write: ControlProgressWrite) async -> ControlResponse {
        var words = ["session", "progress"]
        switch write.report {
        case .remove: words.append("clear")
        case .update(let progress): words += [progress.state.rawValue] + (progress.percent.map { [String($0)] } ?? [])
        }
        words.append(write.paneID.map { "--pane-id=\($0)" } ?? "--pane=\(write.pane.rawValue)")
        return await request(words + ["--target", id.uuidString])
    }
}
