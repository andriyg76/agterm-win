import Foundation
import Testing
@testable import AgtermServerKit

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []
    func add(_ call: String) { lock.withLock { recorded.append(call) } }
    var all: [String] { lock.withLock { recorded } }
}

private struct FakeHost {
    let scratch: ServerScratch
    var proc: String { scratch.root + "/proc" }

    init() throws {
        scratch = try ServerScratch()
        try FileManager.default.createDirectory(atPath: proc + "/self", withIntermediateDirectories: true)
        mounts(1)
    }

    func mounts(_ count: Int, at path: String? = nil) {
        let line = "40 30 0:41 / \(path ?? scratch.runtime) rw,nosuid - tmpfs tmpfs rw"
        let table = ["25 1 0:22 / / rw - overlay overlay rw"] + Array(repeating: line, count: count)
        FileManager.default.createFile(atPath: proc + "/self/mountinfo", contents: Data(table.joined(separator: "\n").utf8))
    }

    /// systemd 255's user manager, which blocks SIGRTMIN+25 among the signals its signalfd reads
    static let reexecBlocked = "7fefc1fe28014a03"
    /// systemd 249's, which has no reexec signal
    static let reexecUnhandled = "7be3c0fe28014a03"

    func process(_ pid: Int32, comm: String, uid: uid_t = getuid(), argv: [String], blocked: String = reexecBlocked) throws {
        let base = "\(proc)/\(pid)"
        try FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: base + "/comm", contents: Data("\(comm)\n".utf8))
        FileManager.default.createFile(atPath: base + "/status", contents: Data("Name:\t\(comm)\nUid:\t\(uid)\t\(uid)\t\(uid)\t\(uid)\nSigBlk:\t\(blocked)\nSigCgt:\t0000000000000000\n".utf8))
        FileManager.default.createFile(atPath: base + "/cmdline", contents: Data(argv.map { $0 + "\0" }.joined().utf8))
    }

    func socket(_ name: String) {
        try? FileManager.default.createDirectory(atPath: scratch.runtime + "/systemd", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: scratch.runtime + "/" + name, contents: Data())
    }

    func bus(calls: Calls, reexecBinds: Bool = true, path: String? = nil) -> UserManagerBus {
        UserManagerBus(runtimeDirectory: path ?? scratch.runtime, proc: proc, reexec: { pid in
            calls.add("reexec \(pid)")
            if reexecBinds { socket("systemd/private") }
        }, restartBus: { calls.add("restart dbus.socket") }, healDeadline: 0.3)
    }
}

struct UserManagerBusTests {
    @Test func aPrivateSocketAtThePathIsReachable() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.socket("systemd/private")
        let calls = Calls()

        #expect(host.bus(calls: calls).heal() == .reachable)
        #expect(calls.all.isEmpty)
    }

    @Test func aManagerWithNothingMountedOverItsDirIsNeverSignalled() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"])
        let calls = Calls()

        #expect(host.bus(calls: calls).heal() == .absent)
        #expect(calls.all.isEmpty)
    }

    @Test func aHiddenManagerIsReexecutedAndItsBusRestarted() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.mounts(2)
        try host.process(1, comm: "systemd", uid: 0, argv: ["/sbin/init"])
        try host.process(90, comm: "systemd", uid: getuid() + 1, argv: ["/usr/lib/systemd/systemd", "--user"])
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"])
        let calls = Calls()
        let bus = host.bus(calls: calls)

        #expect(bus.state == .hidden(manager: 120))
        #expect(bus.heal() == .reachable)
        #expect(calls.all == ["reexec 120", "restart dbus.socket"])
    }

    @Test func aVisibleUserBusIsLeftAlone() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.mounts(2)
        host.socket("bus")
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"])
        let calls = Calls()

        #expect(host.bus(calls: calls).heal() == .reachable)
        #expect(calls.all == ["reexec 120"])
    }

    @Test func aReexecThatBindsNothingLeavesItHidden() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.mounts(2)
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"])
        let calls = Calls()

        #expect(host.bus(calls: calls, reexecBinds: false).heal() == .hidden(manager: 120))
        #expect(calls.all == ["reexec 120"])
    }

    @Test func aManagerWithoutAReexecHandlerIsNeverSignalled() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.mounts(2)
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"], blocked: FakeHost.reexecUnhandled)
        let calls = Calls()

        #expect(host.bus(calls: calls).heal() == .hidden(manager: 120))
        #expect(calls.all.isEmpty)
    }

    @Test func aMountPointWithASpaceMatchesItsEscapedEntry() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        let path = host.scratch.root + "/run dir"
        host.mounts(2, at: host.scratch.root + "/run\\040dir")

        #expect(host.bus(calls: Calls(), path: path).mountsOnRuntimeDirectory() == 2)
    }

    @Test func aRuntimeDirWithATrailingSlashFindsTheMountOverIt() throws {
        let host = try FakeHost()
        defer { host.scratch.remove() }
        host.mounts(2)
        try host.process(120, comm: "systemd", argv: ["/usr/lib/systemd/systemd", "--user"])
        let calls = Calls()
        let bus = host.bus(calls: calls, path: host.scratch.runtime + "/")

        #expect(bus.state == .hidden(manager: 120))
        #expect(bus.heal() == .reachable)
        #expect(calls.all == ["reexec 120", "restart dbus.socket"])
    }

    @Test func aRunnerAsksForItsPlacementAtEachCreate() throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let calls = Calls()
        let runner = ProcessZmxRunner(zmxPath: "/usr/bin/true", socketDirectory: scratch.runtime + "/zmx",
                                      currentPlacement: { calls.add("placement"); return .direct }, baseEnvironment: [:])

        for name in ["agterm-a", "agterm-b"] {
            try runner.create(PaneLaunch(name: name, argv: [], environment: [:], directory: scratch.root))
        }

        #expect(calls.all == ["placement", "placement"])
    }
}
