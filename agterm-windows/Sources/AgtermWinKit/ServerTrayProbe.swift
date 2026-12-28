import Foundation
import agtermCore

/// ServerTrayPaths are the files the tray icon works with: everything beside its own exe, which install puts in
/// .local\lib\agterm-server, and the state directory the server serves (#948).
public struct ServerTrayPaths: Equatable, Sendable {
    public let folder: String
    public let state: String

    public init(folder: String, profile: String) {
        self.folder = folder
        state = profile + #"\.local\state\agterm-win"#
    }

    public var server: String { folder + #"\agterm-server.exe"# }
    public var agtermctl: String { folder + #"\agtermctl.exe"# }
    public var log: String { state + #"\agterm-server.log"# }
    public var socket: String { ControlResolve.socketPath(stateDir: state, appSupport: state) }
}

/// ServerTrayProbe reads the server's state for the icon: the socket first; with no answer, what runs.
public enum ServerTrayProbe {
    public struct Reading: Equatable, Sendable {
        public let state: ServerTrayStatus.State
        public let version: String?
    }

    /// read asks `version`, `tree` and `server.clients` on `socket`; a server that does not answer is starting while its
    /// process runs, agterm's sessions while agterm runs and holds them, a failure when the icon's own start failed, and
    /// stopped otherwise.
    public static func read(socket: String, serverRuns: Bool, agtermRuns: Bool, lastFailure: String?,
                            call: ((ControlRequest) -> ControlResponse?)? = nil) -> Reading {
        let call = call ?? Self.call(socket: socket)
        if let version = call(ControlRequest(cmd: .version)), version.ok {
            let tree = call(ControlRequest(cmd: .tree))?.result?.tree
            let sessions = tree?.workspaces.reduce(0) { $0 + $1.sessions.count } ?? 0
            let clients = call(ControlRequest(cmd: .serverClients))?.result?.clients ?? []
            return Reading(state: .running(sessions: sessions, clients: clients), version: version.result?.app?.version)
        }
        if serverRuns { return Reading(state: .starting, version: nil) }
        if agtermRuns { return Reading(state: .agtermServes, version: nil) }
        if let lastFailure { return Reading(state: .failed(reason: lastFailure), version: nil) }
        return Reading(state: .stopped, version: nil)
    }

    /// gone is the state to show at once when the server's process has ended while the icon still shows it running or
    /// starting: what `read` says of a socket that does not answer, without waiting for a poll. Nil while the process
    /// runs, or when the icon shows something else.
    public static func gone(shown: ServerTrayStatus.State, serverRuns: Bool, agtermRuns: Bool, lastFailure: String?) -> ServerTrayStatus.State? {
        guard !serverRuns else { return nil }
        switch shown {
        case .running, .starting:
            return read(socket: "", serverRuns: false, agtermRuns: agtermRuns, lastFailure: lastFailure, call: { _ in nil }).state
        default:
            return nil
        }
    }

    /// call is the socket call `read` makes for `socket`.
    public static func call(socket: String, timeoutSeconds: Int = 2) -> (ControlRequest) -> ControlResponse? {
        { ControlSocketCall.send($0, socketPath: socket, timeoutSeconds: timeoutSeconds) }
    }
}
