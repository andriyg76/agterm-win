import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A TCP listener on 127.0.0.1 only, for `agtermctl mcp --http`. The descriptors work with `UnixSocket`'s
/// read, write and close on every platform.
enum LoopbackSocket {
    /// Binds 127.0.0.1:`port` and listens. A port already in use fails instead of moving to another one, since
    /// clients are configured with a fixed address.
    static func listening(port: UInt16) throws -> Int32 {
        #if os(Windows)
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw UnixSocket.Failure.system("WSAStartup failed") }
        let raw = WinSDK.socket(AF_INET, SOCK_STREAM, 0)
        guard raw != INVALID_SOCKET else { throw failure("socket()") }
        let fd = Int32(bitPattern: UInt32(truncatingIfNeeded: raw))
        var addr = sockaddr_in()
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.S_un.S_addr = UInt32(0x7f00_0001).bigEndian
        // no SO_REUSEADDR: on Windows it lets a second listener take a port that is in use
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(raw, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(raw, SOMAXCONN) == 0 else {
            let error = failure("listen on 127.0.0.1:\(port)")
            UnixSocket.closeSocket(fd)
            throw error
        }
        return fd
        #else
        let fd = socket(AF_INET, UnixSocket.streamType, 0)
        guard fd >= 0 else { throw failure("socket()") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // only skips TIME_WAIT after a restart; a port another process listens on still fails
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = UInt32(0x7f00_0001).bigEndian
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(fd, SOMAXCONN) == 0 else {
            let error = failure("listen on 127.0.0.1:\(port)")
            UnixSocket.closeSocket(fd)
            throw error
        }
        return fd
        #endif
    }

    /// The next connection, nil when accept failed.
    static func accepted(_ listener: Int32) -> Int32? {
        #if os(Windows)
        let raw = accept(SOCKET(UInt32(bitPattern: listener)), nil, nil)
        return raw == INVALID_SOCKET ? nil : Int32(bitPattern: UInt32(truncatingIfNeeded: raw))
        #else
        let fd = accept(listener, nil, nil)
        guard fd >= 0 else { return nil }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        // UnixSocket.write is a plain write on Darwin, which relies on this to survive a client that hung up
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        return fd
        #endif
    }

    private static func failure(_ what: String) -> UnixSocket.Failure {
        #if os(Windows)
        let code = WSAGetLastError()
        return .system(code == WSAEADDRINUSE ? "\(what): the port is in use" : "\(what) failed: WSA error \(code)")
        #else
        let code = errno
        return .system(code == EADDRINUSE ? "\(what): the port is in use" : "\(what) failed: \(String(cString: strerror(code)))")
        #endif
    }
}
