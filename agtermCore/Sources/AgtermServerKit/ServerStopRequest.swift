import Foundation
import agtermCore

/// ServerStopRequest asks the agterm-server on a socket to stop, as `agtermctl server stop` does, for install, update and
/// uninstall, which then wait for it to save and exit before anything ends it by force (#948).
public enum ServerStopRequest {
    /// send is true when the server answered `server.stop` with ok; false when nothing answers, or the server predates it.
    public static func send(socketPath: String, timeoutSeconds: Int = 5) -> Bool {
        guard let fd = UnixSocket.connected(path: socketPath) else { return false }
        defer { UnixSocket.closeSocket(fd) }
        UnixSocket.setTimeouts(fd, read: timeoutSeconds, write: timeoutSeconds)
        guard var line = try? JSONEncoder().encode(ControlRequest(cmd: .serverStop)) else { return false }
        line.append(UInt8(ascii: "\n"))
        let sent = line.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < raw.count {
                let count = UnixSocket.write(fd, base + offset, raw.count - offset)
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard sent else { return false }
        var reply = Data()
        var byte: UInt8 = 0
        while UnixSocket.read(fd, &byte, 1) == 1, byte != UInt8(ascii: "\n") { reply.append(byte) }
        return (try? JSONDecoder().decode(ControlResponse.self, from: reply))?.ok == true
    }
}
