import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

struct ServerInjectTests {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value = Date(timeIntervalSince1970: 1_000_000)
        var now: Date { lock.withLock { value } }
        func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
    }

    func workspace() -> CatalogWorkspace {
        let pane = CatalogPane(identity: UUID(), daemon: "agterm-" + String(repeating: "a", count: 32),
                               endpoint: ControlZmxEndpoint(executable: "zmx", socketDirectory: "/pc"))
        let fields = CatalogSessionFields(id: UUID(), name: "claude", parent: nil, cwd: "/", primary: pane.identity,
                                          axis: nil, shown: false, lifecycle: .live)
        return CatalogWorkspace(id: UUID(), name: "backend", sessions: [CatalogSession(fields: fields, panes: [pane])])
    }

    func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    @Test func lostPusherStaysOfflineThenDropsAfterTheKeep() async throws {
        let clock = Clock()
        let inject = ServerInject(agtermctl: "/srv/agtermctl") { _ in }
        inject.now = { clock.now }
        var fds: [Int32] = [0, 0]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        inject.acceptPusher(fds[0])
        for frame in [InjectFrame.hello(id: "pc1", host: "LAPTOP", version: 1), .catalog([workspace()])] {
            let line = frame.line
            _ = line.withUnsafeBytes { UnixSocket.write(fds[1], $0.baseAddress!, line.count) }
        }
        await waitUntil { inject.workspaces.first?.name == "LAPTOP · backend" }
        #expect(inject.workspaces.map(\.name) == ["LAPTOP · backend"])
        UnixSocket.closeSocket(fds[1])
        await waitUntil { inject.workspaces.first?.name.hasSuffix("(offline)") == true }
        #expect(inject.workspaces.map(\.name) == ["LAPTOP · backend (offline)"])
        clock.advance(ServerInject.offlineKeep - 1)
        #expect(inject.workspaces.count == 1)
        clock.advance(2)
        #expect(inject.workspaces.isEmpty)
    }
}
