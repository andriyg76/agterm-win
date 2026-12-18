import Foundation
#if os(Windows)
import WinSDK
#endif

/// StandardError writes diagnostics to standard error and never traps.
/// FileHandle.standardError.write(_:) traps when the write fails, which it always does in a GUI or task-started process on
/// Windows (#757); on Windows it also keeps the handle it first read, which a detached start replaces with the log.
public enum StandardError {
    public static func write(_ text: String) {
        let bytes = Array(text.utf8)
        #if os(Windows)
        guard let handle = GetStdHandle(STD_ERROR_HANDLE), handle != INVALID_HANDLE_VALUE else { return }
        var written: DWORD = 0
        _ = bytes.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        #else
        try? FileHandle.standardError.write(contentsOf: bytes)
        #endif
    }

    public static func line(_ text: String) {
        write(text + "\n")
    }
}
