import ArgumentParser
import Foundation
import agtermCore

/// ServerClients is `agtermctl server clients`: who views the agterm-server on the socket now.
struct ServerClients: RequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "clients",
        abstract: "List the viewers connected to the agterm-server on the socket.",
        discussion: """
        One line per address and device: the address the viewers' ssh came from (or "this host" when there is none), the \
        device a phone says it is, how many viewers (ssh connections) share it, how many catalogs and sessions they follow, \
        and since when. The address and the device are what \
        the viewer said, nothing more. agterm-win and a Mac's agterm refuse it: only agterm-server answers.
        """)

    @OptionGroup var options: BasicOptions

    func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .serverClients) }

    func run() throws {
        let reply = try SocketClient(path: options.socketPath()).send(try makeRequest())
        guard !options.json, reply.response.ok else {
            SocketClient.printResponse(reply, json: options.json)
            if !reply.response.ok { throw ExitCode.failure }
            return
        }
        let clients = reply.response.result?.clients ?? []
        print(clients.isEmpty ? "no viewers" : clients.map(Self.line).joined(separator: "\n"))
    }

    static func line(_ client: ControlServerClient) -> String {
        var parts = [client.address ?? "this host"]
        if let device = client.device { parts.append(PresentationDevice(rawValue: device)?.displayName ?? device) }
        if client.connections > 1 { parts.append("\(client.connections) connections") }
        parts.append("\(client.catalogs) catalog\(client.catalogs == 1 ? "" : "s")")
        parts.append("\(client.sessions) session\(client.sessions == 1 ? "" : "s")")
        let since = Date(timeIntervalSince1970: client.since)
        parts.append("since " + since.formatted(.iso8601))
        return parts.joined(separator: "  ")
    }
}

/// ServerStop is `agtermctl server stop`: the agterm-server on the socket saves and exits.
struct ServerStop: RequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop the agterm-server on the socket.",
        discussion: """
        The server answers, then saves its catalog, lets go of its state directory and exits, as a console stop or SIGTERM \
        makes it. The sessions' programs keep running, and its next start takes them back; viewers lose the connection until \
        then. A server run by systemd or a sign-in task is not restarted by this. agterm-win and a Mac's agterm refuse it.
        """)

    @OptionGroup var options: BasicOptions

    func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .serverStop) }
}

#if os(Linux)
/// Server is the agterm-server group on Linux, where agtermctl only talks to the server it runs beside.
struct Server: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "The agterm-server on the socket.",
                                                    subcommands: [ServerClients.self, ServerStop.self])
}
#endif
