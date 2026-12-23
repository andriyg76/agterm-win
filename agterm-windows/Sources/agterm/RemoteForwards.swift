import Foundation
import AgtermWinKit
import agtermCore

/// RemoteForwards holds each remote's `forward` tunnels in one ssh or plink process while its server window is open.
/// Windows OpenSSH shares no connection, so a `LocalForward` on every remote command would rebind its ports each time.
@MainActor
enum RemoteForwards {
    private final class Tunnel {
        let pairs: [String]
        let process: HiddenProcess?
        var reason: String?

        init(pairs: [String], process: HiddenProcess?, reason: String?) {
            self.pairs = pairs
            self.process = process
            self.reason = reason
        }
    }

    private static var tunnels: [String: Tunnel] = [:]

    /// start runs `name`'s tunnel process unless one already runs; a remote with no `forward` has none.
    static func start(_ name: String) {
        if let open = tunnels[name], open.process?.isRunning == true { return }
        guard let entry = RemoteCommands.current.entries.first(where: { $0.name == name }), let argv = entry.forwardArgv,
              let pairs = entry.record?.forward else {
            tunnels[name] = nil
            return
        }
        let line = RemoteHost.commandLine(argv)
        do {
            let process = try HiddenProcess(commandLine: line, captureErrors: true)
            process.closeInput()
            let tunnel = Tunnel(pairs: pairs, process: process, reason: nil)
            tunnels[name] = tunnel
            log("remote \(name): forward \(pairs.joined(separator: " ")) started (pid \(process.processID)): \(line)")
            Thread {
                let errors = RemoteCommands.outputText(process.readErrorsToEnd()).trimmingCharacters(in: .whitespacesAndNewlines)
                process.waitUntilExit()
                let status = process.terminationStatus
                DispatchQueue.main.async { MainActor.assumeIsolated { ended(name, tunnel, status: status, errors: errors) } }
            }.start()
        } catch {
            tunnels[name] = Tunnel(pairs: pairs, process: nil, reason: "\(error)")
            log(.warn, "remote \(name): forward could not start: \(error)")
            NativeApp.serverShell(name)?.noticesChanged()
        }
    }

    /// stop ends `name`'s tunnel process.
    static func stop(_ name: String) {
        guard let tunnel = tunnels.removeValue(forKey: name) else { return }
        tunnel.process?.terminate()
        log("remote \(name): forward stopped")
    }

    static func stopAll() {
        for name in tunnels.keys { stop(name) }
    }

    private static func ended(_ name: String, _ tunnel: Tunnel, status: Int32, errors: String) {
        guard tunnels[name] === tunnel else { return }
        tunnel.reason = errors.isEmpty ? "exited \(status)" : errors
        log(.warn, "remote \(name): forward exited \(status): \(errors)")
        NativeApp.serverShell(name)?.noticesChanged()
    }

    /// readback is `name`'s tunnel for `window.list`, nil when it has none.
    static func readback(_ name: String) -> ControlRemoteForward? {
        tunnels[name].map { ControlRemoteForward(pairs: $0.pairs, running: $0.process?.isRunning == true, reason: $0.reason) }
    }

    /// notice says `name`'s tunnel stopped, nil while it runs or has none.
    static func notice(_ name: String) -> NoticeBar.Message? {
        guard let tunnel = tunnels[name], tunnel.process?.isRunning != true else { return nil }
        return NoticeBar.Message(source: "forward:\(name)",
                                 text: "Tunnel \(tunnel.pairs.joined(separator: ", ")) to \(name) stopped: \(tunnel.reason ?? "unknown")",
                                 severity: .error, actions: [.openLog])
    }
}
