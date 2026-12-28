import AgtermWinKit
import Foundation
import agtermCore

/// The ways out of the hold an SSH agent's refusal leaves (umputun/agterm#1257): a server window's logins
/// (`window.remote.reconnect`, its notice's Retry) and one session's stream (`session.reconnect`).
extension NativeShell {
    static let noStreamToReconnect = "session has no stream to its origin to reconnect"

    /// resumeServerLogins lets `server`'s window log in again and connects what waits for a login.
    func resumeServerLogins(_ server: Server) {
        log("native shell: \(server.name): logins resumed")
        server.remote.resumeLogins()
        // its server panes that lost their link wait for the catalog to log in first, as its streams do
        server.panesAwaitCatalog = RemoteReconnectBook.shared.entries.values.contains { self.server(of: $0.session) === server }
        keepReconnectTimer()
        layout()
    }

    func reconnectRemoteWindow(_ window: Foundation.UUID) -> String? {
        guard let server = servers.first(where: { NativeControl.remoteWindowID($0.name) == window }) else {
            return "remote window is not connected"
        }
        if case .refused(let reason) = server.remote.mirror.state { return reason }
        resumeServerLogins(server)
        return nil
    }

    /// canRetryConnection is Retry Connection's state on row `id`: nil for a row with no stream to its origin, else whether
    /// the stream waits for a link it may log in for now. A server window's paused logins wait for the window's Retry.
    func canRetryConnection(_ id: Foundation.UUID) -> Bool? {
        if let client = attachedPresentations.clients[id] { return client.waiting }
        guard let server = servers.first(where: { $0.remote.store.session(withID: id) != nil }),
              let waiting = server.remote.streamWaiting(id) else { return nil }
        return waiting && !server.remote.logins.paused
    }

    /// retryConnection is the row menu's Retry Connection, `session.reconnect` from the sidebar.
    func retryConnection(_ id: Foundation.UUID) {
        if let refusal = reconnectSession(id) { present(.notice("The connection could not be retried: \(refusal)")) }
    }

    func reconnectSession(_ id: Foundation.UUID) -> String? {
        if let client = attachedPresentations.clients[id] { return client.reconnect() ? nil : Self.noStreamToReconnect }
        guard let server = servers.first(where: { $0.remote.store.session(withID: id) != nil }) else { return Self.noStreamToReconnect }
        if server.remote.logins.paused {
            let after = server.remote.logins.cancelled.map { "after \($0)" } ?? "after the SSH agent refused one"
            return "the window's logins to \(server.remote.host.name) are paused \(after): "
                + "run window remote reconnect \(NativeControl.remoteWindowID(server.name).uuidString)"
        }
        return server.remote.reconnectPresentation(id) ? nil : Self.noStreamToReconnect
    }
}
