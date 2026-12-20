import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// ZmxDaemonProbe is agterm-win's `AppStore.daemonProbe`, the Windows side of a Mac's `ZmxDaemonForeground.probe`: a
/// pane's daemon from the kernel alone, by its socket's peer pid, then its shell from one Toolhelp snapshot, reading the
/// creation time of only the daemon and its children. No daemon has to answer and no `zmx list` runs, which would wait
/// on every other daemon, so a status write or an attach can ask it on the main thread.
enum ZmxDaemonProbe {
    /// getPeerPID is afunix.h's `SIO_AF_UNIX_GETPEERPID`, `_WSAIOR(IOC_VENDOR, 256)`, a macro Swift does not import.
    private static let getPeerPID: DWORD = 0x5800_0100

    /// probe reports `pane`'s daemon in `directory`: its shell, or absent when no socket exists at the pane's name. A
    /// socket that refuses, a peer with no single shell found, or a lookup that fails otherwise is unknown.
    static func probe(directory: String, pane: Foundation.UUID) -> DaemonProbe {
        let path = directory + "/" + ZmxSupport.localDaemonName(for: pane)
        guard let fd = UnixSocket.connected(path: path) else { return socketMissing(path) ? .absent : .unknown }
        // the connection stays open until the shell is matched, as on a Mac
        defer { UnixSocket.closeSocket(fd) }
        guard let daemon = peerPID(fd) else { return .unknown }
        let children = ForegroundCommand.snapshot().filter { $0.parent == daemon && $0.pid != daemon }
        let table = [ProcessRecord(pid: Int32(bitPattern: daemon), started: started(daemon))] + children.map { child in
            ProcessRecord(pid: Int32(bitPattern: child.pid), started: started(child.pid), parent: Int32(bitPattern: child.parent),
                          executable: child.executable)
        }
        guard let shell = WindowsDaemonShell.shell(ofDaemon: Int32(bitPattern: daemon), in: table) else { return .unknown }
        return .running(leader: shell)
    }

    /// peerPID is the pid of the process listening at the other end of `fd`, the daemon that bound the socket.
    private static func peerPID(_ fd: Int32) -> UInt32? {
        var pid: ULONG = 0
        var returned: DWORD = 0
        let result = WSAIoctl(SOCKET(UInt32(bitPattern: fd)), getPeerPID, nil, 0, &pid, DWORD(MemoryLayout<ULONG>.size), &returned,
                              nil, nil)
        return result == 0 && pid > 0 ? UInt32(pid) : nil
    }

    /// socketMissing is whether `path`, or its folder, provably does not exist.
    private static func socketMissing(_ path: String) -> Bool {
        let (attributes, error): (DWORD, DWORD) = path.withCString(encodedAs: UTF16.self) { wide in
            let attributes = GetFileAttributesW(wide)
            return (attributes, GetLastError())
        }
        return attributes == DWORD.max && (error == DWORD(ERROR_FILE_NOT_FOUND) || error == DWORD(ERROR_PATH_NOT_FOUND))
    }

    /// started is `pid`'s creation time in `WindowsDaemonShell.started` units, 0 for a process this account cannot open.
    private static func started(_ pid: UInt32) -> Int64 {
        guard let process = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, pid) else { return 0 }
        defer { CloseHandle(process) }
        var creation = FILETIME(), exit = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(process, &creation, &exit, &kernel, &user) else { return 0 }
        return WindowsDaemonShell.started(fileTimeTicks: Int64(creation.dwHighDateTime) << 32 | Int64(creation.dwLowDateTime))
    }
}
