import Foundation
import Testing
@testable import agtermCore

struct RelayCatalogTests {
    @Test func aRelayedSnapshotNamesNoPathOfTheFarHost() throws {
        let far = ControlZmxEndpoint(executable: "/opt/far/bin/zmx", socketDirectory: "/tmp/far-zmx")
        let pane = CatalogPane(identity: UUID(), daemon: "agterm-p", endpoint: far)
        let fields = CatalogSessionFields(id: UUID(), name: "s", parent: nil, cwd: "/", primary: pane.identity, axis: nil, shown: false,
                                          lifecycle: .live, scratch: CatalogScratch(pane: pane, shown: false),
                                          page: CatalogPage(kind: "url", identity: "https://example.com", endpoint: far))
        let snapshot = CatalogSnapshot(epoch: "e", rev: 3, catalogID: UUID(), versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                       workspaces: [CatalogWorkspace(id: UUID(), name: "w", sessions: [CatalogSession(fields: fields, panes: [pane])])])
        let window = UUID()

        let relayed = RelayCatalog.relayed(snapshot, window: window)

        let text = String(decoding: try JSONEncoder().encode(relayed), as: UTF8.self)
        #expect(!text.contains("far"))
        #expect(relayed.catalogID == window && relayed.relay == true)
    }

    @Test func aRelayedAttachFindsItsPaneByThePortableNameOrAgtermShsHash() throws {
        let identity = try #require(UUID(uuidString: "3F2504E0-4F89-41D3-9A0C-0305E82C3301"))
        let far = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        let pane = CatalogPane(identity: identity, daemon: ZmxSupport.daemonName(for: identity), endpoint: far)
        let scratch = CatalogPane(identity: identity, daemon: ZmxSupport.scratchDaemonName(for: identity), endpoint: far)
        let fields = CatalogSessionFields(id: UUID(), name: "s", parent: nil, cwd: "/", primary: identity, axis: nil, shown: false,
                                          lifecycle: .live, scratch: CatalogScratch(pane: scratch, shown: false))
        let catalog = CatalogSnapshot(epoch: "e", rev: 1, catalogID: UUID(), versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                      workspaces: [CatalogWorkspace(id: UUID(), name: "w", sessions: [CatalogSession(fields: fields, panes: [pane])])])

        // agterm-sh's testdata/lines.json vectors
        #expect(RelayCatalog.pane(named: "9XSJVU61FMMzkAoB", in: catalog)?.daemon == "agterm-3f2504e04f8941d39a0c0305e82c3301")
        #expect(RelayCatalog.pane(named: "09XSJVU61FMMzkAo", in: catalog)?.daemon == "agterm-scratch-3f2504e04f8941d39a0c0305e82c3301")
        #expect(RelayCatalog.pane(named: pane.daemon, in: catalog)?.endpoint == far)
        #expect(RelayCatalog.pane(named: "9XSJVU61FMMzkAoC", in: catalog) == nil)
        var args = ControlArgs()
        (args.window, args.relay) = (UUID().uuidString, ControlRelayRequest(kind: .attach))
        for name in ["9XSJVU61FMMzkAoB", "09XSJVU61FMMzkAo"] {
            #expect((try? ControlZmxRelay.parse(ControlRequest(cmd: .zmxRelay, target: name, args: args)).get())?.daemon == name)
        }
    }

    @Test func aRelayIsNeverOfferedOnAndAnOlderHostsServerWindowNeverOffered() {
        func node(_ name: String, remote: Bool = false, exposed: Bool?, relay: Bool? = nil) -> ControlWindowNode {
            var node = ControlWindowNode(id: UUID().uuidString, name: name, open: true, active: false)
            node.remote = remote ? ControlRemoteWindow(host: "c", catalogID: nil, state: nil) : nil
            (node.exposed, node.relay) = (exposed, relay)
            return node
        }
        let relay = node("relay", remote: true, exposed: true, relay: true)
        let windows = [node("old", exposed: nil), node("old server", remote: true, exposed: nil), node("shown", remote: true, exposed: true), relay]

        #expect(RemoteOriginWindow.offered(windows).map(\.name) == ["old", "shown"])
        #expect((try? RemoteOriginWindow.choose(host: "a", windows: windows, requested: relay.id).get()) == nil)
    }

    @MainActor @Test func onlyARowOfARelayedWindowReadsBackAsRelayed() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "w")
        let window = UUID()
        func row(_ endpoint: ControlZmxEndpoint) throws -> Session {
            let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/", remoteHost: "a", remoteSessionID: UUID().uuidString))
            session.remotePresentation = RemotePresentationState(binding: RemoteBinding(
                remoteSessionID: session.id.uuidString, daemonsByLocalPane: [:], presentationVersion: 1,
                origin: RemoteBinding.Origin(host: "a", endpoint: endpoint, sessionName: "s"), catalogOwned: true))
            return session
        }
        let relayed = try row(ControlZmxEndpoint(executable: "C:/agterm/agtermctl.exe", socketDirectory: "agterm-relay:\(window.uuidString)"))
        let served = try row(ControlZmxEndpoint(executable: "/usr/bin/zmx", socketDirectory: "/tmp/zmx"))
        store.relayedHost = "c"

        let nodes = store.controlTree(paneForeground: { _ in nil }).workspaces.flatMap(\.sessions)

        let node = try #require(nodes.first { $0.id == relayed.id.uuidString })
        #expect(node.kind == "relayed" && node.host == "c" && node.via == "a")
        #expect(nodes.first { $0.id == served.id.uuidString }?.kind == nil)
    }
}
