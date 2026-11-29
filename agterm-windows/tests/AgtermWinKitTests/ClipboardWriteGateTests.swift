import AgtermWinKit
import Foundation
import Testing

struct ClipboardWriteGateTests {
    @Test func allowWritesAndDenyDropsWithoutAsking() {
        var gate = ClipboardWriteGate()
        let pane = UUID()
        #expect(gate.request("a", from: pane, mode: .allow) == .write("a"))
        #expect(gate.request("a", from: pane, mode: .deny) == .drop)
    }

    @Test func askHoldsOnePromptPerPaneAndWritesItsLatestText() {
        var gate = ClipboardWriteGate()
        let pane = UUID(), other = UUID()
        #expect(gate.request("a", from: pane, mode: .ask) == .ask)
        #expect(gate.request("b", from: pane, mode: .ask) == .queued)
        #expect(gate.request("c", from: other, mode: .ask) == .ask)
        #expect(gate.answer(for: pane, allow: true, remember: false) == "b")
        #expect(gate.answer(for: other, allow: false, remember: false) == nil)
        #expect(gate.request("d", from: pane, mode: .ask) == .ask)
    }

    @Test func aRememberedAnswerSettlesLaterWritesForTheRun() {
        var gate = ClipboardWriteGate()
        let pane = UUID()
        _ = gate.request("a", from: pane, mode: .ask)
        #expect(gate.answer(for: pane, allow: false, remember: true) == nil)
        #expect(gate.request("b", from: UUID(), mode: .ask) == .drop)
        #expect(gate.request("b", from: pane, mode: .allow) == .write("b"))
    }
}
