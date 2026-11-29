import Foundation

/// UserManagerBus gets a systemd user manager's sockets back after a later mount over `XDG_RUNTIME_DIR` hides them, as
/// WSLg's runtime dir bound over `/run/user/<uid>` does at some WSL boots: the manager runs, but systemctl, systemd-run
/// and D-Bus clients find nothing at the path. A reexec, SIGRTMIN+25, which the manager's own user may send, binds its
/// private socket again where the path now resolves; restarting `dbus.socket` then does the same for the user bus.
/// Linux only. Without a stacked mount on the runtime dir it never signals, so a scratch dir cannot reach a live manager.
public struct UserManagerBus: Sendable {
    public enum State: Equatable, Sendable {
        case reachable
        /// the manager runs, but a mount over the runtime dir hides its private socket
        case hidden(manager: Int32)
        /// no socket and nothing hiding one: no user manager, or one still starting
        case absent
    }

    let runtimeDirectory: String
    let proc: String
    let reexec: @Sendable (Int32) -> Void
    let restartBus: @Sendable () -> Void
    let healDeadline: TimeInterval

    public init?(environment: [String: String]) {
        guard let runtime = environment["XDG_RUNTIME_DIR"], runtime.hasPrefix("/") else { return nil }
        let systemctl = ServerPlacement.executable("systemctl", environment: environment)
        self.init(runtimeDirectory: runtime, proc: "/proc", reexec: Self.signalReexec, restartBus: {
            guard let systemctl else { return }
            _ = try? ServerProcess.run([systemctl, "--user", "restart", "dbus.socket"], environment: environment,
                                       directory: "/", timeout: 10)
        })
    }

    init(runtimeDirectory: String, proc: String, reexec: @escaping @Sendable (Int32) -> Void,
         restartBus: @escaping @Sendable () -> Void, healDeadline: TimeInterval = 5) {
        self.runtimeDirectory = runtimeDirectory
        self.proc = proc
        self.reexec = reexec
        self.restartBus = restartBus
        self.healDeadline = healDeadline
    }

    public var state: State {
        if exists("systemd/private") { return .reachable }
        guard mountsOnRuntimeDirectory() > 1, let manager = managerPID() else { return .absent }
        return .hidden(manager: manager)
    }

    /// heal reexecs a hidden manager, waits for its private socket and then rebinds a missing user bus; it returns the
    /// state it leaves.
    @discardableResult
    public func heal() -> State {
        guard case .hidden(let manager) = state else { return state }
        reexec(manager)
        let deadline = Date().addingTimeInterval(healDeadline)
        while !exists("systemd/private"), Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        if exists("systemd/private"), !exists("bus") { restartBus() }
        return state
    }

    /// watch calls `changed` each time this process's mount table changes, which is when WSLg's mount lands after the
    /// server started. Linux only.
    public func watch(_ changed: @escaping @Sendable () -> Void) {
        #if os(Linux)
        let proc = proc
        Thread.detachNewThread {
            let fd = open(proc + "/self/mountinfo", O_RDONLY)
            guard fd >= 0 else { return }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                // reading the table to its end arms the next POLLPRI
                lseek(fd, 0, SEEK_SET)
                while read(fd, &buffer, buffer.count) > 0 {}
                var change = pollfd(fd: fd, events: Int16(POLLPRI), revents: 0)
                if poll(&change, 1, -1) < 0, errno != EINTR { return }
                changed()
            }
        }
        #endif
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: (runtimeDirectory as NSString).appendingPathComponent(name))
    }

    /// mountsOnRuntimeDirectory counts the mountinfo entries whose mount point, field 5 with octal escapes, is the dir.
    func mountsOnRuntimeDirectory() -> Int {
        guard let table = ProcFile.text(atPath: proc + "/self/mountinfo") else { return 0 }
        let escaped = runtimeDirectory.replacingOccurrences(of: "\\", with: "\\134").replacingOccurrences(of: " ", with: "\\040")
            .replacingOccurrences(of: "\t", with: "\\011").replacingOccurrences(of: "\n", with: "\\012")
        return table.split(whereSeparator: \.isNewline).filter { line in
            let fields = line.split(separator: " ", maxSplits: 5)
            return fields.count > 4 && fields[4] == escaped
        }.count
    }

    /// managerPID is this user's `systemd --user`: a process of this real uid named systemd whose argv holds `--user`.
    func managerPID() -> Int32? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: proc) else { return nil }
        let uid = "\(getuid())"
        return entries.compactMap(Int32.init).sorted().first { pid in
            let base = "\(proc)/\(pid)"
            guard ProcFile.text(atPath: base + "/comm")?.trimmingCharacters(in: .newlines) == "systemd",
                  let status = ProcFile.text(atPath: base + "/status"),
                  let uids = status.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Uid:") }),
                  uids.split(whereSeparator: \.isWhitespace).dropFirst().first.map(String.init) == uid,
                  let argv = ProcFile.data(atPath: base + "/cmdline") else { return false }
            return argv.split(separator: 0).contains { String(decoding: $0, as: UTF8.self) == "--user" }
        }
    }

    private static let signalReexec: @Sendable (Int32) -> Void = { pid in
        #if os(Linux)
        _ = kill(pid, __libc_current_sigrtmin() + 25)
        #endif
    }
}

extension ServerPlacement {
    /// healing heals a hidden user manager now and whenever the mounts change, and detects the placement at each call,
    /// so a manager that WSLg's mount hid after the server started still gets each new daemon its scope.
    static func healing(environment: [String: String]) -> @Sendable () -> ServerPlacement {
        let bus = UserManagerBus(environment: environment)
        let heal: @Sendable () -> Void = {
            guard let bus, case .hidden(let manager) = bus.state else { return }
            let outcome = bus.heal() == .reachable ? "reexecuted it" : "it stays unreachable"
            FileHandle.standardError.write(Data(
                "agterm-server: a mount over \(bus.runtimeDirectory) hid systemd user manager \(manager); \(outcome)\n".utf8))
        }
        heal()
        bus?.watch(heal)
        return {
            heal()
            return detect(environment: environment)
        }
    }
}
