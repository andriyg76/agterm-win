import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

/// ServerLog writes the server's diagnostics to standard error.
public enum ServerLog {
    /// report never traps: FileHandle.standardError does when a write fails, and on Windows it keeps the handle it
    /// first read, which a detached start replaces with the log.
    public static func report(_ line: String) {
        HostLog.rotateStandardErrorIfFull()
        let bytes = Array("agterm-server: \(line)\n".utf8)
        #if os(Windows)
        guard let handle = GetStdHandle(STD_ERROR_HANDLE), handle != INVALID_HANDLE_VALUE else { return }
        var written: DWORD = 0
        _ = bytes.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        #else
        try? FileHandle.standardError.write(contentsOf: bytes)
        #endif
    }
}
