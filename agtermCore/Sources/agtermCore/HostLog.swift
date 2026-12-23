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

    /// rotateIfFull moves the text of `path` to `path.1` and empties `path` once it is over `limit`; the caller holds the lock.
    static func rotateIfFull(_ path: String) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber,
              size.intValue > limit, let text = read(path),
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
    #if os(Windows)
    /// Writer keeps the log and its lock file open for a process that logs often, as agterm-win does from its main thread.
    /// Opening the log for each line, as `append` does, waits while Defender scans what the line before it wrote: about a
    /// frame per line when lines come close together (#891).
    public final class Writer: @unchecked Sendable {
        private let path: String
        private let lock = NSLock()
        private let dates = ISO8601DateFormatter()
        private var handle: HANDLE?
        private var lockHandle: HANDLE?
        /// name is the open log's own path as Windows spelled it when it was opened.
        private var name: [UInt16] = []

        public init(_ file: URL) { path = file.path }

        deinit {
            if let handle { CloseHandle(handle) }
            if let lockHandle { CloseHandle(lockHandle) }
        }

        /// append adds one `ISO8601 message` line at the end of the file, under the lock every writer of it takes, so a line
        /// never falls between another writer's copy of a full file and its truncation.
        public func append(_ message: String) {
            lock.lock()
            defer { lock.unlock() }
            let line = Array("\(dates.string(from: Date())) \(message)\n".utf8)
            if lockHandle == nil { lockHandle = Self.open(path + ".lock", access: DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE)) }
            var region = OVERLAPPED()
            // without its lock file the line is still worth writing, as in `locked`
            let held = lockHandle.map { LockFileEx($0, DWORD(LOCKFILE_EXCLUSIVE_LOCK), 0, 1, 0, &region) } ?? false
            defer {
                if held, let lockHandle {
                    var region = OVERLAPPED()
                    UnlockFileEx(lockHandle, 0, 1, 0, &region)
                }
            }
            guard let handle = current() else { return }
            var written: DWORD = 0
            _ = line.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &written, nil) }
        }

        /// current is the open log, opened again once it was deleted or renamed, and moved to `NAME.1` first once it is full; the caller
        /// holds the lock.
        private func current() -> HANDLE? {
            var info = BY_HANDLE_FILE_INFORMATION()
            if let handle {
                if GetFileInformationByHandle(handle, &info), info.nNumberOfLinks > 0, Self.name(of: handle) == name {
                    // the move truncates this same file, so the open handle goes on at its new end
                    if info.nFileSizeHigh > 0 || Int(info.nFileSizeLow) > HostLog.limit { HostLog.rotateIfFull(path) }
                    return handle
                }
                CloseHandle(handle)
                self.handle = nil
            }
            HostLog.rotateIfFull(path)
            handle = Self.open(path, access: DWORD(FILE_APPEND_DATA) | DWORD(FILE_READ_ATTRIBUTES))
            name = handle.map(Self.name) ?? []
            return handle
        }

        /// name(of:) asks the open file where it is now, which opens nothing.
        private static func name(of handle: HANDLE) -> [UInt16] {
            var buffer = [UInt16](repeating: 0, count: 1024)
            let length = GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED))
            return length < buffer.count ? Array(buffer.prefix(Int(length))) : []
        }

        private static func open(_ path: String, access: DWORD) -> HANDLE? {
            let opened = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_ALWAYS),
                            DWORD(FILE_ATTRIBUTE_NORMAL), nil)
            }
            return opened == INVALID_HANDLE_VALUE ? nil : opened
        }
    }
    #endif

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

    /// read is the file at `path`, opened shared with its writers.
    private static func read(_ path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.readToEnd() ?? Data()
    }
}

#if !os(Windows)
// outside HostLog, whose own `write` hides the C one
private func appendBytes(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) {
    _ = write(fd, bytes.baseAddress, bytes.count)
}
#endif
