import Foundation

/// SessionRestartRefusal is why `session.restart` names no pane it can replace; nothing has been ended.
public struct SessionRestartRefusal: Error, Equatable, Sendable {
    public let message: String
}

extension Session {
    /// restartPane is the pane `session.restart` replaces, with macOS `resolveRestartTarget`'s refusals: a token that
    /// resolves to nothing is refused even beside `--pane`, since the role may by now name another terminal.
    public func restartPane(_ options: ControlSessionRestartOptions) -> Result<StatusPane, SessionRestartRefusal> {
        if let token = options.paneID, paneRole(forToken: token) == nil {
            return .failure(SessionRestartRefusal(message: "unknown pane id: \(token)"))
        }
        let pane: StatusPane
        switch paneAddress(token: options.paneID, pane: options.pane) {
        case .unknownToken(let token): return .failure(SessionRestartRefusal(message: "unknown pane id: \(token)"))
        case .pane(.scratch), .pane(nil): return .failure(SessionRestartRefusal(message: "session.restart does not address the scratch pane"))
        case .pane(let resolved?): pane = resolved
        }
        if pane == .right, !hasSplit { return .failure(SessionRestartRefusal(message: "session has no split pane")) }
        return .success(pane)
    }
}
