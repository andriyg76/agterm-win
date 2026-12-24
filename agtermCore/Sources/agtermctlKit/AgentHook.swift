import ArgumentParser
import Foundation
import agtermCore

/// `agent-hook` is what an agent's hook runs on Windows: it forwards the event, its payload and the pane's `AGTERM_*`
/// to agterm as one `agent.hook` request and keeps no rules of its own. It always exits 0, so a hook never fails the agent.
struct AgentHook: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "agent-hook",
        abstract: "Forward an agent's hook event to agterm (an agent hook, payload on stdin).",
        shouldDisplay: false
    )

    /// callSeconds bounds the whole exchange, which `SocketClient` bounds only per connect, write and read: an agterm that
    /// takes the connection and never answers would otherwise hold the agent's turn for three times as long.
    static let callSeconds: TimeInterval = 2
    static let payloadBytes = 1 << 20

    @Argument var agent: String
    @Argument var event: String
    @Option(name: .long, help: "Base64 text to print first, the reply the agent reads.") var print: String?
    @Option(name: .long, help: "The status an agterm predating agent.hook sets: STATE[+blink][+auto-reset].") var fallback: String?

    func run() {
        if let print, let data = Data(base64Encoded: print) { FileHandle.standardOutput.write(data) }
        let env = ProcessInfo.processInfo.environment
        guard let session = env["AGTERM_SESSION_ID"], !session.isEmpty, let socket = env["AGTERM_SOCKET"], !socket.isEmpty else { return }
        let payload = isatty(STDIN_FILENO) == 0
            ? BoundedInput.read(from: STDIN_FILENO, limit: Self.payloadBytes, until: Date().addingTimeInterval(2)) : nil
        let hook = ControlAgentHook(agent: agent, event: event, ppid: Self.parent, payload: payload.map { String(decoding: $0, as: UTF8.self) },
                                    env: env.filter { $0.key.hasPrefix("AGTERM_") })
        var args = ControlArgs()
        args.agentHook = hook
        // JSON escaping can carry a payload under the cap past the wire's; the event still counts without it
        if let line = try? JSONEncoder().encode(ControlRequest(cmd: .agentHook, target: session, args: args)),
           line.count > ControlWire.maxRequestLineBytes {
            args.agentHook?.payload = nil
        }
        let client = SocketClient(path: socket, callTimeout: Self.callSeconds)
        let request = ControlRequest(cmd: .agentHook, target: session, args: args)
        // a reply past the deadline counts as none, so only an older agterm's refusal sets the fallback
        guard let reply = Self.exchange(request, with: client, within: Self.callSeconds),
              reply.response.refusesUnknown(.agentHook), let fallback else { return }
        let words = fallback.split(separator: "+").map(String.init)
        var status = ControlArgs()
        status.status = words.first
        status.blink = words.contains("blink") ? true : nil
        status.autoReset = words.contains("auto-reset") ? true : nil
        status.pane = env["AGTERM_PANE"].flatMap { StatusPane(controlName: $0) == nil ? nil : $0 }
        _ = try? client.exchange(ControlRequest(cmd: .sessionStatus, target: session, args: status))
    }

    /// exchange runs the call on its own thread and gives up on it after `seconds`; the process exits soon after either way.
    static func exchange(_ request: ControlRequest, with client: SocketClient, within seconds: TimeInterval) -> SocketReply? {
        // the worker alone touches the box until it signals, and nothing reads it after a timeout
        final class Box: @unchecked Sendable {
            let client: SocketClient, request: ControlRequest
            var reply: SocketReply?
            init(_ client: SocketClient, _ request: ControlRequest) { (self.client, self.request) = (client, request) }
        }
        let box = Box(client, request), done = DispatchSemaphore(value: 0)
        let worker: @Sendable () -> Void = {
            box.reply = try? box.client.exchange(box.request)
            done.signal()
        }
        Thread(block: worker).start()
        return done.wait(timeout: .now() + seconds) == .success ? box.reply : nil
    }

    static var parent: Int? {
        #if os(Windows)
        WindowsProcessList.parent()
        #else
        Int(getppid())
        #endif
    }
}
