import Foundation
#if os(Windows)
    import WinSDK
#endif
@testable import agtermCore

struct SocketPairFailure: Error {}

/// connectedSockets are two connected stream sockets: a socketpair, or on Windows, which has none, a listening AF_UNIX
/// socket's accepted end and the end that connected to it.
func connectedSockets() throws -> (Int32, Int32) {
    #if os(Windows)
        let path = NSTemporaryDirectory() + "sp-\(UUID().uuidString.prefix(8)).sock"
        let listener = try UnixSocket.listening(path: path)
        defer {
            UnixSocket.closeSocket(listener)
            _ = path.withCString { _unlink($0) }
        }
        guard let client = UnixSocket.connected(path: path) else { throw SocketPairFailure() }
        let accepted = accept(SOCKET(UInt32(bitPattern: listener)), nil, nil)
        guard accepted != INVALID_SOCKET else {
            UnixSocket.closeSocket(client)
            throw SocketPairFailure()
        }
        return (Int32(bitPattern: UInt32(truncatingIfNeeded: accepted)), client)
    #else
        var ends: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, UnixSocket.streamType, 0, &ends) == 0 else { throw SocketPairFailure() }
        return (ends[0], ends[1])
    #endif
}
