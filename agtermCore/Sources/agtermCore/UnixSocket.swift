import Foundation
#if os(Windows)
import WinSDK

public typealias mode_t = Int32

/// Windows probe: AF_UNIX stream sockets through Winsock (afunix.h). Descriptors stay Int32 at the API, so a
/// SOCKET is narrowed on creation and widened on each call; Winsock handles fit in 32 bits in practice.
public enum UnixSocket {
    private static let started: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()

    public static func write(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        Int(WinSDK.send(SOCKET(UInt32(bitPattern: fd)), bytes.assumingMemoryBound(to: CChar.self), Int32(count), 0))
    }

    public static func shutdown(_ fd: Int32) {
        _ = WinSDK.shutdown(SOCKET(UInt32(bitPattern: fd)), Int32(SD_BOTH))
    }

    public static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        WinSDK.connect(SOCKET(UInt32(bitPattern: fd)), address, length)
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case pathTooLong(String)
        case system(String)

        public var description: String {
            switch self {
            case .pathTooLong(let path): "socket path too long (\(path.utf8.count) bytes): \(path)"
            case .system(let message): message
            }
        }
    }

    public static let streamType = SOCK_STREAM

    public static func address(for path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = path.utf8CString
        guard bytes.count <= capacity else { return nil }
        addr.sun_family = ADDRESS_FAMILY(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            bytes.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        return addr
    }

    public static func listening(path: String, mode: mode_t = 0o600) throws -> Int32 {
        guard var addr = address(for: path) else { throw Failure.pathTooLong(path) }
        let fd = streamSocket()
        guard fd >= 0 else { throw Failure.system("socket() failed: \(errnoText())") }
        _ = path.withCString { _unlink($0) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(SOCKET(UInt32(bitPattern: fd)), $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let message = errnoText()
            closeSocket(fd)
            throw Failure.system("bind(\(path)) failed: \(message)")
        }
        guard listen(SOCKET(UInt32(bitPattern: fd)), SOMAXCONN) == 0 else {
            let message = errnoText()
            closeSocket(fd)
            _ = path.withCString { _unlink($0) }
            throw Failure.system("listen(\(path)) failed: \(message)")
        }
        return fd
    }

    public static func connected(path: String) -> Int32? {
        guard var addr = address(for: path) else { return nil }
        let fd = streamSocket()
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            closeSocket(fd)
            return nil
        }
        return fd
    }

    public static func closeSocket(_ fd: Int32) {
        _ = closesocket(SOCKET(UInt32(bitPattern: fd)))
    }

    /// setTimeouts bounds each receive and send on `fd`, in seconds; 0 waits forever.
    public static func setTimeouts(_ fd: Int32, read: Int, write: Int) {
        for (option, seconds) in [(SO_RCVTIMEO, read), (SO_SNDTIMEO, write)] {
            var milliseconds = DWORD(seconds * 1000)
            withUnsafeBytes(of: &milliseconds) {
                _ = setsockopt(SOCKET(UInt32(bitPattern: fd)), SOL_SOCKET, option,
                               $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count))
            }
        }
    }

    /// read receives up to `count` bytes, 0 at end of stream and negative on failure, as POSIX read does.
    public static func read(_ fd: Int32, _ bytes: UnsafeMutableRawPointer, _ count: Int) -> Int {
        Int(recv(SOCKET(UInt32(bitPattern: fd)), bytes.assumingMemoryBound(to: CChar.self), Int32(count), 0))
    }

    private static func streamSocket() -> Int32 {
        guard started else { return -1 }
        let s = socket(AF_UNIX, streamType, 0)
        return s == INVALID_SOCKET ? -1 : Int32(bitPattern: UInt32(truncatingIfNeeded: s))
    }

    private static func errnoText() -> String { "WSA error \(WSAGetLastError())" }
}
#else
#if canImport(Musl)
import Musl
#endif

/// UnixSocket is the portable spelling of a local stream socket: Glibc types `SOCK_STREAM` as an enum, and
/// `sun_path` is 104 bytes on Darwin and 108 on Linux.
public enum UnixSocket {
    /// write sends `count` bytes on socket `fd` without raising SIGPIPE: a plain write on Darwin, whose sockets set
    /// SO_NOSIGPIPE, and send with MSG_NOSIGNAL on Linux, which has no such option.
    public static func write(_ fd: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.write(fd, bytes, count)
        #elseif canImport(Glibc)
        Glibc.send(fd, bytes, count, Int32(MSG_NOSIGNAL))
        #else
        Musl.send(fd, bytes, count, Int32(MSG_NOSIGNAL))
        #endif
    }

    public static func read(_ fd: Int32, _ bytes: UnsafeMutableRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
        Darwin.read(fd, bytes, count)
        #elseif canImport(Glibc)
        Glibc.read(fd, bytes, count)
        #else
        Musl.read(fd, bytes, count)
        #endif
    }

    public static func closeSocket(_ fd: Int32) {
        #if canImport(Darwin)
        _ = Darwin.close(fd)
        #elseif canImport(Glibc)
        _ = Glibc.close(fd)
        #else
        _ = Musl.close(fd)
        #endif
    }

    /// setTimeouts bounds each receive and send on `fd`, in seconds; 0 waits forever.
    public static func setTimeouts(_ fd: Int32, read: Int, write: Int) {
        var receive = timeval(tv_sec: read, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &receive, socklen_t(MemoryLayout<timeval>.size))
        var send = timeval(tv_sec: write, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &send, socklen_t(MemoryLayout<timeval>.size))
    }

    public static func shutdown(_ fd: Int32) {
        #if canImport(Darwin)
        _ = Darwin.shutdown(fd, SHUT_RDWR)
        #elseif canImport(Glibc)
        _ = Glibc.shutdown(fd, Int32(SHUT_RDWR))
        #else
        _ = Musl.shutdown(fd, Int32(SHUT_RDWR))
        #endif
    }

    public static func connect(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
        #if canImport(Darwin)
        Darwin.connect(fd, address, length)
        #elseif canImport(Glibc)
        Glibc.connect(fd, address, length)
        #else
        Musl.connect(fd, address, length)
        #endif
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case pathTooLong(String)
        case system(String)

        public var description: String {
            switch self {
            case .pathTooLong(let path): "socket path too long (\(path.utf8.count) bytes): \(path)"
            case .system(let message): message
            }
        }
    }

    #if canImport(Glibc)
    public static let streamType = Int32(SOCK_STREAM.rawValue)
    #else
    public static let streamType = SOCK_STREAM
    #endif

    /// address is `path` as a `sockaddr_un`, nil when it does not fit with its terminator.
    public static func address(for path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        let bytes = path.utf8CString
        guard bytes.count <= capacity else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            bytes.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        return addr
    }

    /// listening binds `path` with `mode` and listens with the system's largest backlog. A file already at
    /// `path` is removed first, so the caller must own the path, as a state-directory lock makes it.
    public static func listening(path: String, mode: mode_t = 0o600) throws -> Int32 {
        guard var addr = address(for: path) else { throw Failure.pathTooLong(path) }
        let fd = streamSocket()
        guard fd >= 0 else { throw Failure.system("socket() failed: \(errnoText())") }
        unlink(path)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0 else {
            let message = errnoText()
            close(fd)
            throw Failure.system("bind(\(path)) failed: \(message)")
        }
        chmod(path, mode)
        guard listen(fd, SOMAXCONN) == 0 else {
            let message = errnoText()
            close(fd)
            unlink(path)
            throw Failure.system("listen(\(path)) failed: \(message)")
        }
        return fd
    }

    /// connected is a blocking connection to `path`, nil when nothing accepts there.
    public static func connected(path: String) -> Int32? {
        guard var addr = address(for: path) else { return nil }
        let fd = streamSocket()
        guard fd >= 0 else { return nil }
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    // close-on-exec from creation, so a child spawned meanwhile cannot hold it open: atomic on Linux; Darwin has no
    // SOCK_CLOEXEC, so a spawn between socket() and fcntl can still inherit it
    private static func streamSocket() -> Int32 {
        #if canImport(Darwin)
        let fd = socket(AF_UNIX, streamType, 0)
        if fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return fd
        #elseif canImport(Glibc)
        return socket(AF_UNIX, streamType | Int32(SOCK_CLOEXEC.rawValue), 0)
        #else
        return socket(AF_UNIX, streamType | Int32(SOCK_CLOEXEC), 0)
        #endif
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }
}
#endif
