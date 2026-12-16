import Foundation
#if os(Windows)
import WinSDK
#endif

extension URL {
    /// nativePath is the path in the platform's own spelling: `URL.path` spells a drive path with forward slashes,
    /// which an authorized_keys command must not carry.
    var nativePath: String {
        #if os(Windows)
        withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? path
        #else
        path
        #endif
    }
}

#if os(Windows)
extension Phone.Pair {
    // a console line ends in CR LF
    static func windowsReadAnswer(from fd: Int32, until deadline: Date) -> String? {
        BoundedInput.blockingRead(from: fd, limit: 64, until: deadline, line: true)
            .map { String(decoding: $0.last == 0x0D ? $0.dropLast() : $0, as: UTF8.self) }
    }

    static func windowsOnInterrupt(_ cleanup: @escaping @Sendable () -> Void) {
        interruptCleanup = cleanup
        _ = SetConsoleCtrlHandler({ _ in
            Phone.Pair.interruptCleanup?()
            Foundation.exit(130)
        }, true)
    }

    nonisolated(unsafe) private static var interruptCleanup: (@Sendable () -> Void)?
}

extension Phone.Redeem {
    static func windowsInput() throws -> Data {
        guard let input = BoundedInput.blockingRead(from: STDIN_FILENO, limit: inputLimit, until: Date().addingTimeInterval(15),
                                                    line: false) else {
            throw SocketClientError("no request of at most \(inputLimit) bytes arrived on stdin within 15 seconds")
        }
        return input
    }
}
#endif
