import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RelayedPresentationTests {
    final class Sink: PresentationSink {
        var bodies: [PresentationFrame.Body] = []
        var gen = 0

        func offer(_ frame: PresentationFrame) -> Bool {
            if bodies.isEmpty { gen = frame.gen }
            bodies.append(frame.body)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
    }

    @Test func aRelayedAskGoesToTheLeadingViewerAnswersUpAsTheFarHostsAndComesBackWithTheLead() throws {
        let hub = PresentationHub(staleTimeout: 30)
        let work = RelayedWork(hub: hub)
        let (session, pane) = (UUID(), UUID())
        let viewer = Sink()
        let hello = PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind, PresentationHub.offerIdentityKind], mode: .presenter)
        let id = try hub.subscribe(session: session, hello: hello, sink: viewer) { PresentationSnapshot(status: nil, hud: nil) }
        let lead = { (panes: [UUID]) in
            hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: panes))), from: id)
        }
        lead([pane])
        let ask = { PresentationAsk(PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                    pane: .identity(pane), owner: 7, offer: 3) }

        let answered = ask()
        #expect(work.handDown(.askRequest(answered), session: session, window: UUID(), primary: nil) == .viewer(viewer.gen))
        guard case .askRequest(let handed)? = viewer.bodies.last else { Issue.record("no ask handed down"); return }
        #expect(handed.owner == viewer.gen && handed.id == answered.id)
        let answer = PresentationAskAnswer(id: handed.id, owner: handed.owner, button: "yes", offer: handed.offer)
        #expect(work.upstream(.askResolve(answer), session: session, from: viewer.gen)
            == .send(.askResolve(PresentationAskAnswer(id: answered.id, owner: 7, button: "yes", offer: 3))))

        let moved = ask()
        work.handDown(.askRequest(moved), session: session, window: UUID(), primary: nil)
        lead([])
        let back = work.reconcile(session: session, primary: nil)
        #expect(back.show == [.askRequest(moved)])
        guard case .askDismiss(let dismissed)? = viewer.bodies.last else { Issue.record("no dismissal"); return }
        #expect(dismissed.id == moved.id && dismissed.owner == viewer.gen)
    }

    @Test func aRestartOfTheFarHostReachesViewersAsItsRespawns() {
        var state = RelayedPresentationState()
        let first = PresentationRespawns(epoch: "e1", generations: ["agterm-a": 1])
        _ = state.take(.snapshot(PresentationSnapshot(status: nil, hud: nil, respawns: first)))
        #expect(state.take(.respawn(PresentationRespawns(epoch: "e1", generations: ["agterm-b": 2]))).count == 1)
        #expect(state.snapshot().respawns == PresentationRespawns(epoch: "e1", generations: ["agterm-a": 1, "agterm-b": 2]))

        let restarted = PresentationRespawns(epoch: "e2", generations: [:])
        #expect(state.take(.snapshot(PresentationSnapshot(status: nil, hud: nil, respawns: restarted))) == [.respawn(restarted)])
        #expect(state.snapshot().respawns == restarted)
    }
    @Test func aWithdrawnWindowsHandedDownWorkComesBackOrIsRefusedToTheFarHost() throws {
        let hub = PresentationHub(staleTimeout: 30)
        let work = RelayedWork(hub: hub)
        let (session, pane, window) = (UUID(), UUID(), UUID())
        let viewer = Sink()
        let hello = PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind, PresentationHub.offerIdentityKind], mode: .presenter)
        let id = try hub.subscribe(session: session, hello: hello, sink: viewer) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: [pane]))), from: id)
        let ask = PresentationAsk(PendingAsk(id: "a", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                  pane: .identity(pane), owner: 7, offer: 3)
        let overlay = PresentationOverlay(job: "j", pane: .identity(pane), sizePercent: nil, backgroundColor: nil, follow: false, wait: false)
        #expect(work.handDown(.askRequest(ask), session: session, window: window, primary: nil) == .viewer(viewer.gen))
        #expect(work.handDown(.overlayRequest(overlay), session: session, window: window, primary: nil) == .viewer(viewer.gen))

        let outcomes = work.withdraw(window: window).map(\.outcome)

        #expect(outcomes.contains(.show(.askRequest(ask))))
        #expect(outcomes.contains(.send(.overlayRejected(PresentationOverlayChange(job: "j")))))
        #expect(viewer.bodies.contains(.overlayClose(PresentationOverlayChange(job: "j"))))
        #expect(work.window(ofJob: "j") == nil)
        #expect(work.withdraw(window: window).isEmpty)
    }

    @Test func aRelayedStatusKeepsTheFarHostsStamp() {
        var state = RelayedPresentationState()
        _ = state.take(.snapshot(PresentationSnapshot(status: nil, hud: nil, statusSince: 10)))
        #expect(state.snapshot().statusSince == 10)

        _ = state.take(.status(nil), statusSince: 20)

        #expect(state.statusSince == 20)
        #expect(state.snapshot().statusSince == 20)
    }

    @Test func aRelayedViewerIsNotAgreedRenamesItsHostDoesNotForward() {
        #expect(!PresentationHub.relayedKinds(speaking: PresentationHub.supportedKinds).contains(PresentationHub.nameKind))
    }
}
