import ArgumentParser
import Foundation
import agtermCore

extension Window {
    struct Tint: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Tint a window's name in the title bar (a color, or clear); agterm-win draws it.",
            discussion: """
            window tint red                  a dot of the color beside the window's name
            window tint red --on name        the name in a capsule of the color
            window tint 9f3c teal --on icon,name
            window tint clear                remove the tint

            The title bar shows a name you gave the window (window rename); an auto-named window shows the dot alone.
            A remote window's tint is its server's, shared by every viewer.
            Persists across a relaunch; read back as window list's tint and tintOn.
            """)
        @Argument(help: "Window id, unique prefix, or 'active'.") var id: String = "active"
        @Argument(help: ArgumentHelp(TintRequest.colorHelp)) var value: String?
        @Option(name: .long, help: ArgumentHelp(TintRequest.onHelp)) var on: String?
        @OptionGroup var options: BasicOptions
        @OptionGroup var operation: OperationOptions

        // a lone positional binds to `id`, so `window tint teal` arrives as id "teal" with no value
        private var resolved: (id: String, value: String) { value.map { (id, $0) } ?? ("active", id) }

        func validate() throws { try TintRequest.validate(resolved.value, on: on) }

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: .windowTint, target: resolved.id, args: TintRequest.args(resolved.value, on: on)))
        }
    }
}

/// `--timeout`: agterm for Windows waits for the window to connect.
extension Window.Remote.Open {
    static let pollDelay: TimeInterval = 0.5

    func run() throws {
        guard let timeout else { return try defaultRun() }
        let path = options.socketPath()
        let reply = try SocketClient(path: path).send(try makeRequest())
        guard reply.response.ok, let id = reply.response.result?.id else {
            SocketClient.printResponse(reply, json: options.json, echoID: true)
            throw ExitCode.failure
        }
        let outcome = try Self.awaitConnect(id: id, limit: 2 * timeout + 120,
                                            send: { try SocketClient(path: path).send($0).response },
                                            sleep: Thread.sleep(forTimeInterval:),
                                            now: { TimeInterval(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000 })
        switch outcome {
        case .connected:
            SocketClient.printResponse(reply, json: options.json, echoID: true)
        case .failed(let reason):
            // the app's reason already names the window
            let line = reason.hasPrefix("\(host):") ? reason : "\(host): \(reason)"
            FileHandle.standardError.write(Data((line + "\n").utf8))
            throw ExitCode.failure
        }
    }

    enum Outcome: Equatable {
        case connected
        case failed(String)
    }

    /// awaitConnect polls `window.list` until the window `id` leaves connecting: connected, or disconnected or refused
    /// with the app's reason, which carries the remote command's last output lines. Past `limit` it gives up.
    static func awaitConnect(id: String, limit: TimeInterval, send: (ControlRequest) throws -> ControlResponse,
                             sleep: (TimeInterval) -> Void, now: () -> TimeInterval) throws -> Outcome {
        let deadline = now() + limit
        while true {
            let list = try send(ControlRequest(cmd: .windowList))
            guard list.ok, let windows = list.result?.windows else {
                throw SocketClientError(list.error ?? "window.list response missing windows")
            }
            guard let remote = windows.first(where: { $0.id == id })?.remote else { return .failed("the window closed") }
            switch remote.state {
            case "connected": return .connected
            case "disconnected", "refused": return .failed(remote.reason ?? remote.state ?? "")
            default: break
            }
            if now() >= deadline { return .failed("still connecting after \(Int(limit)) s") }
            sleep(pollDelay)
        }
    }
}
