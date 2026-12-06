import Foundation
import agtermCore

/// ServerProbe is `server install`'s first step on every platform: `RemoteHostProbe` through the caller's own spawn,
/// with each refusal worded as the command's error.
enum ServerProbe {
    /// target is the release asset a host takes and the shell its install lines run in, or the reason it takes none.
    static func target(_ connection: TerminfoInstall.Connection, capture: RemoteHostProbe.Capture) throws
        -> (target: ServerInstall.Target, shell: RemoteHostProbe.Shell) {
        let platform = try self.platform(connection, capture: capture)
        let server = RemoteHostProbe.server(for: platform, host: connection.destination)
        guard let target = server.target else {
            if case .unavailable(let reason) = server { throw SocketClientError(reason) }
            throw SocketClientError("no agterm-server release for \(connection.destination)")
        }
        return (target, platform.shell)
    }
}

extension ServerProbe {
    /// report is `server probe`'s output: the platform and what agterm-server offers it, human or JSON.
    static func report(host: String, platform: RemoteHostProbe.Platform, json: Bool) -> String {
        let server = RemoteHostProbe.server(for: platform, host: host)
        if json {
            var object: [String: Any] = ["host": host, "shell": platform.shell.rawValue, "system": platform.system,
                                         "architecture": platform.architecture]
            switch server {
            case .linux(let architecture): object["server"] = ["available": true, "asset": "linux-\(architecture)"]
            case .windows(let architecture): object["server"] = ["available": true, "asset": "windows-\(architecture)"]
            case .unavailable(let reason): object["server"] = ["available": false, "reason": reason]
            }
            let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        let verdict = switch server {
        case .linux(let architecture): "agterm-server: linux-\(architecture)"
        case .windows(let architecture): "agterm-server: windows-\(architecture)"
        case .unavailable(let reason): "agterm-server: none: \(reason)"
        }
        return ["shell: \(platform.shell.rawValue)", "system: \(platform.system)", "architecture: \(platform.architecture)", verdict]
            .joined(separator: "\n")
    }

    /// platform runs the probe, with its failures worded as the command's errors.
    static func platform(_ connection: TerminfoInstall.Connection, capture: RemoteHostProbe.Capture) throws -> RemoteHostProbe.Platform {
        let host = connection.destination
        do {
            return try RemoteHostProbe.run(connection, capture: capture)
        } catch RemoteHostProbe.Failure.unknownShell(let printed) {
            throw SocketClientError("could not tell which shell \(host) runs commands in; agterm speaks sh and cmd"
                + (printed.isEmpty ? "" : ": \(printed)"))
        } catch RemoteHostProbe.Failure.unreadablePlatform(let printed) {
            throw SocketClientError("could not read \(host)'s system and architecture" + (printed.isEmpty ? "" : ": \(printed)"))
        }
    }
}
