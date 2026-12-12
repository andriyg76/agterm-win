import Foundation

extension Data {
    /// `write(to:options: .atomic)`, retried on Windows: replacing a file that was itself replaced a moment ago, or one
    /// another process still holds, fails with access denied or a sharing violation until the old handle closes.
    public func writeAtomically(to url: URL) throws {
        #if os(Windows)
        var pause = 0.01
        while true {
            do { return try write(to: url, options: .atomic) } catch CocoaError.fileWriteNoPermission where pause < 0.5 {
                Thread.sleep(forTimeInterval: pause)
                pause *= 2
            }
        }
        #else
        try write(to: url, options: .atomic)
        #endif
    }
}

extension String {
    public func writeAtomically(to url: URL) throws {
        try Data(utf8).writeAtomically(to: url)
    }
}
