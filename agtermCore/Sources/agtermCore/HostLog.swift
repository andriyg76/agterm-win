import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// HostLog is this host's ordinary log, which `phone redeem` writes to, and the size rule every agterm log file keeps:
/// past `limit` its text moves to `NAME.1`, replacing the one there, and the file starts empty, so a log is at most two
/// files. Windows writes `agterm-win.log` in the state directory, the file agterm-win's own log is; Linux writes
/// `agterm-server.log`, which install.sh's detached server appends to; macOS keeps no log file and uses the system log.
/// The move is a copy and a truncation, not a rename: agterm-server's standard handles stay open on the file, and a
/// truncated file keeps every append handle writing at its new end.
public enum HostLog {
    public static let limit = 4 << 20

    /// files are the logs a redeem may have written: the state directory's, and the default one when `AGTERM_STATE_DIR`
    /// moves it, since sshd runs a phone's redeem without that variable.
    public static func files(environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        #if os(Windows)
        let name: String? = "agterm-win.log"
        #elseif os(Linux)
        let name: String? = "agterm-server.log"
        #else
        let name: String? = nil
        #endif
        guard let name else { return [] }
        let plain = ControlResolve.defaultStateDirectory(environment: environment)
        let state = environment[DebugStateDirectory.environmentKey].flatMap { $0.isEmpty ? nil : $0 } ?? plain
        return (state == plain ? [state] : [state, plain]).map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
    }

    /// write logs `message` to the first of `files`, or to the system log where there is none.
    public static func write(_ message: String, environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let file = files(environment: environment).first else {
            #if canImport(Darwin)
            message.withCString { text in withVaList([text]) { vsyslog(LOG_NOTICE, "agterm: %s", $0) } }
            #endif
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        append(message, to: file)
    }

    /// append adds one `ISO8601 message` line at the end of `file`, opened for appending, shared, and closed again.
    public static func append(_ message: String, to file: URL) {
        let line = Array("\(ISO8601DateFormatter().string(from: Date())) \(message)\n".utf8)
        locked(file.path) {
            rotateIfFull(file.path)
            #if os(Windows)
            let handle = file.path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(FILE_APPEND_DATA), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return }
            defer { CloseHandle(handle) }
            var written: DWORD = 0
            _ = line.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
            #else
            let fd = open(file.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            defer { close(fd) }
            line.withUnsafeBytes { appendBytes(fd, $0) }
            #endif
        }
    }

    /// rotateStandardErrorIfFull applies the size rule to the file standard error writes to, when it is one: the log a
    /// server's start points it at. Call it before each write.
    public static func rotateStandardErrorIfFull() {
        #if os(Windows)
        guard let handle = GetStdHandle(STD_ERROR_HANDLE), handle != INVALID_HANDLE_VALUE,
              GetFileType(handle) == DWORD(FILE_TYPE_DISK) else { return }
        var size = LARGE_INTEGER()
        guard GetFileSizeEx(handle, &size), size.QuadPart > Int64(limit) else { return }
        var name = [WCHAR](repeating: 0, count: Int(MAX_PATH) * 4)
        let count = Int(GetFinalPathNameByHandleW(handle, &name, DWORD(name.count), DWORD(FILE_NAME_NORMALIZED)))
        guard count > 0, count < name.count else { return }
        var path = String(decoding: name[..<count], as: UTF16.self)
        if path.hasPrefix(#"\\?\"#), !path.hasPrefix(#"\\?\UNC\"#) { path.removeFirst(4) }
        locked(path) { rotateIfFull(path) }
        #elseif os(Linux)
        var status = stat()
        guard fstat(2, &status) == 0, status.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), Int(status.st_size) > limit,
              let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/fd/2") else { return }
        locked(path) { rotateIfFull(path) }
        #endif
    }

    /// tail is the last lines of each of `files`, up to `bytes` of each.
    public static func tail(_ files: [URL], bytes: Int = 256 << 10) -> [String] {
        files.flatMap { file -> [String] in
            guard let data = read(file.path, last: bytes) else { return [] }
            return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        }
    }

    /// rotateIfFull moves the text of `path` to `path.1` and empties `path` once it is over `limit`; the caller holds the lock.
    static func rotateIfFull(_ path: String) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber,
              size.intValue > limit, let text = read(path, last: nil),
              (try? text.write(to: URL(fileURLWithPath: path + ".1"))) != nil else { return }
        #if os(Windows)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return }
        SetEndOfFile(handle)
        CloseHandle(handle)
        #else
        _ = truncate(path, 0)
        #endif
    }

    /// locked runs `body` holding the lock file beside `path` that every writer and rotation of it shares; without the
    /// lock it still runs.
    private static func locked(_ path: String, _ body: () -> Void) {
        #if os(Windows)
        if (try? WindowsFileReplace.exclusive(path + ".lock", body)) == nil { body() }
        #else
        let fd = open(path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { close(fd) } }
        body()
        #endif
    }

    /// read is the end of the file at `path`, its last `last` bytes or all of it, opened shared with its writers.
    private static func read(_ path: String, last: Int?) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let end = (try? handle.seekToEnd()) ?? 0
        let start = last.map { end > UInt64($0) ? end - UInt64($0) : 0 } ?? 0
        try? handle.seek(toOffset: start)
        return try? handle.readToEnd() ?? Data()
    }
}

#if !os(Windows)
// outside HostLog, whose own `write` hides the C one
private func appendBytes(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) {
    _ = write(fd, bytes.baseAddress, bytes.count)
}
#endif
