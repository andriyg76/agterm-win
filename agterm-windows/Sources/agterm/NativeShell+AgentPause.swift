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

    func reconnectSession(_ id: Foundation.UUID) -> String? {
        if let client = attachedPresentations.clients[id] { return client.reconnect() ? nil : Self.noStreamToReconnect }
        guard let server = servers.first(where: { $0.remote.store.session(withID: id) != nil }) else { return Self.noStreamToReconnect }
        if server.remote.logins.paused {
            return "the window's logins to \(server.remote.host.name) are paused after the SSH agent refused one: "
                + "run window remote reconnect \(NativeControl.remoteWindowID(server.name).uuidString)"
        }
        return server.remote.reconnectPresentation(id) ? nil : Self.noStreamToReconnect
    }
}
