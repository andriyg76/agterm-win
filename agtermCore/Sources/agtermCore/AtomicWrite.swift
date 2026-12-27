import Foundation

extension Data {
    /// `write(to:options: .atomic)`, retried on Windows while another handle holds the file (`retryingWhileHeld`).
    public func writeAtomically(to url: URL) throws {
        #if os(Windows)
        try retryingWhileHeld({ ($0 as? CocoaError)?.code == .fileWriteNoPermission }) { try write(to: url, options: .atomic) }
        #else
        try write(to: url, options: .atomic)
        #endif
    }
}

#if os(Windows)
/// retryingWhileHeld runs `body` again for about half a second while it fails as `held` says: replacing a file that was
/// itself replaced a moment ago, or one another process still holds, fails with access denied or a sharing violation
/// until the old handle closes.
func retryingWhileHeld<T>(_ held: (Error) -> Bool, _ body: () throws -> T) throws -> T {
    var pause = 0.01
    while true {
        do { return try body() } catch let error where pause < 0.5 && held(error) {
            HeldRetry.observer?()
            Thread.sleep(forTimeInterval: pause)
            pause *= 2
        }
    }
}

/// HeldRetry lets a test act when `retryingWhileHeld` meets a held file, instead of racing it on a clock.
enum HeldRetry {
    @TaskLocal static var observer: (@Sendable () -> Void)?
}
#endif

extension String {
    public func writeAtomically(to url: URL) throws {
        try Data(utf8).writeAtomically(to: url)
    }
}
