import Foundation
import Testing
@testable import agtermCore

struct OriginCatalogRuleTests {
    private func serve(_ candidate: OriginWindowCandidate?, live: Bool = true) -> Result<OriginCatalogServe, OriginCatalogRefusal> {
        OriginCatalogRule.serve(candidate, window: "w", liveActive: live)
    }

    @Test func anOwnWindowIsServedOnlyInLiveSessionsWhileShownAndOpen() {
        #expect(serve(.own(name: "a", exposed: true, open: true)) == .success(.own))
        #expect(serve(.own(name: "a", exposed: true, open: true), live: false) == .failure(.unknown("w")))
        #expect(serve(.own(name: "a", exposed: false, open: true)) == .failure(.hidden("a")))
        #expect(serve(.own(name: "a", exposed: true, open: false)) == .failure(.closed("a")))
        #expect(serve(nil) == .failure(.unknown("w")))
    }

    @Test func aServerWindowIsRelayedOneHopOnceShownEvenOutsideLiveSessions() {
        #expect(serve(.server(name: "h2", exposed: true, relay: false), live: false) == .success(.relay))
        #expect(serve(.server(name: "h2", exposed: false, relay: false)) == .failure(.hidden("h2")))
        #expect(serve(.server(name: "h2", exposed: true, relay: nil)) == .failure(.closed("h2")))
        #expect(serve(.server(name: "h2", exposed: true, relay: true)) == .failure(.remote("h2")))
        #expect(serve(.remote(name: "mac · work")) == .failure(.remote("mac · work")))
    }

    @Test func listedIsExactlyWhatAHelloIsServed() {
        #expect(OriginCatalogRule.listed(.server(name: "h2", exposed: true, relay: false), liveActive: false))
        #expect(!OriginCatalogRule.listed(.server(name: "h2", exposed: true, relay: true), liveActive: true))
        #expect(!OriginCatalogRule.listed(.own(name: "a", exposed: true, open: true), liveActive: false))
    }

    @Test func aRelayAnswerCarriesTheFarHostsCommandForAListedPaneOnly() throws {
        let identity = UUID()
        let far = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        let pane = CatalogPane(identity: identity, daemon: ZmxSupport.daemonName(for: identity), endpoint: far)
        let fields = CatalogSessionFields(id: UUID(), name: "s", parent: nil, cwd: "/", primary: identity, axis: nil, shown: false,
                                          lifecycle: .live)
        let catalog = CatalogSnapshot(epoch: "e", rev: 1, catalogID: UUID(), versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                      workspaces: [CatalogWorkspace(id: UUID(), name: "w", sessions: [CatalogSession(fields: fields, panes: [pane])])])
        let window = UUID()
        func relay(_ kind: ControlRelayRequest.Kind, daemon: String?) -> ControlZmxRelay {
            ControlZmxRelay(window: window, kind: kind, daemon: daemon, lead: nil)
        }

        let attach = relay(.attach, daemon: pane.daemon).answer(host: "h2", catalog: catalog)
        let command = try #require(attach.result?.relay)
        #expect(attach.ok && command.window == window.uuidString && command.daemon == pane.daemon)
        #expect(command.argv == (try RemoteSession.attachCommand(host: "h2", endpoint: far, daemon: pane.daemon)))
        #expect(relay(.check, daemon: pane.daemon).answer(host: "h2", catalog: catalog).ok)
        #expect(relay(.paste, daemon: nil).answer(host: "h2", catalog: catalog).result?.relay?.argv
            == (try RemoteSession.pasteReceiveCommand(host: "h2")))
        let gone = relay(.check, daemon: ZmxSupport.daemonName(for: UUID())).answer(host: "h2", catalog: catalog)
        #expect(!gone.ok && gone.error == "the session is gone from the window")
    }

    @Test func aRedirectRefusesWithTheCommandForTheHost() {
        let window = UUID()
        let response = ControlRelayCommand.redirect(window: window, host: "h2") { ["ssh", $0, "job"] }
        #expect(!response.ok && response.result?.relay == ControlRelayCommand(argv: ["ssh", "h2", "job"], window: window.uuidString))
    }

    @MainActor @Test func aRelayedViewerIsAgreedWhatTheHostForwardsButNoHeldQuestion() {
        let kinds = PresentationHub.relayedKinds(speaking: ["status", PresentationHub.heldQuestionKind])
        #expect(kinds == ["status", PresentationHub.asksOnlyKind])
    }
}
