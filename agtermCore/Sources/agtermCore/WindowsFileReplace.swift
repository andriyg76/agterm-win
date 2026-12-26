#if os(Windows)
import Foundation
import WinSDK

/// WindowsFileReplace is the Windows form of the lock-then-rename edit `AuthorizedPhones` and `PhonePushBook` make with
/// flock and rename(2): a byte-range lock on a lock file beside the target, and MoveFileEx over the target.
enum WindowsFileReplace {
    struct Failure: Error {
        let message: String
    }

    /// exclusive runs `body` holding the lock on `path`, waiting for another writer; the lock file is never removed, as a
    /// later writer would lock a new file and exclude nobody.
    static func exclusive<T>(_ path: String, _ body: () throws -> T) throws -> T {
        let fd = open(path, O_CREAT | O_RDWR | _O_BINARY | _O_NOINHERIT, 0o600)
        guard fd >= 0 else { throw Failure(message: "cannot open \(path): \(String(cString: strerror(errno)))") }
        defer { close(fd) }
        let handle = HANDLE(bitPattern: _get_osfhandle(fd))
        var locking = OVERLAPPED()
        guard LockFileEx(handle, DWORD(LOCKFILE_EXCLUSIVE_LOCK), 0, 1, 0, &locking) else {
            throw Failure(message: "cannot lock \(path): Win32 error \(GetLastError())")
        }
        defer {
            var unlocking = OVERLAPPED()
            _ = UnlockFileEx(handle, 0, 1, 0, &unlocking)
        }
        return try body()
    }

    /// replace writes `bytes` to a temporary file beside `target`, then moves it over `target`, so a reader never sees
    /// half a file.
    static func replace(_ target: URL, with bytes: Data) throws {
        let name = ".\(target.lastPathComponent).agterm-\(UUID().uuidString)"
        let temporary = target.deletingLastPathComponent().appendingPathComponent(name)
        do {
            try bytes.write(to: temporary)
        } catch {
            throw Failure(message: "cannot write \(temporary.path): \(error.localizedDescription)")
        }
        do {
            try retryingWhileHeld({ ($0 as? MoveFailure)?.held == true }) {
                let moved = native(temporary).withCString(encodedAs: UTF16.self) { source in
                    native(target).withCString(encodedAs: UTF16.self) {
                        MoveFileExW(source, $0, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
                    }
                }
                if !moved { throw MoveFailure(code: GetLastError()) }
            }
        } catch let failure as MoveFailure {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure(message: "cannot replace \(target.path): Win32 error \(failure.code)")
        }
    }

    private struct MoveFailure: Error {
        let code: DWORD
        var held: Bool { code == DWORD(ERROR_ACCESS_DENIED) || code == DWORD(ERROR_SHARING_VIOLATION) }
    }

    private static func native(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }
}
#endif
