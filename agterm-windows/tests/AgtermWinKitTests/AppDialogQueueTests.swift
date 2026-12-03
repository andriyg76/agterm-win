import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct AppDialogQueueTests {
    @Test func aDialogWaitsForTheSlotAndAnswersThroughItsCompletion() throws {
        let controller = PickController(askRegistry: AskRegistry())
        #expect(controller.openAsk(PendingAsk(id: "control", title: "Control", buttons: [ControlAskButton(id: "ok", label: "OK")])))
        let queue = AppDialogQueue()
        var answers: [AppDialog.Answer] = []
        let run = queue.enqueue(.confirm("Close?"), controller: controller, open: { _ in }, then: { answers.append($0) })
        queue.sync()
        #expect(!run.opened && queue.shown == nil)
        controller.cancelAsk()
        queue.sync()
        #expect(queue.shown === run && controller.pendingAsk?.id == run.id)
        NativeAsk.Slot.app(run).answer(0)
        #expect(answers == [AppDialog.Answer(buttonID: "ok")] && controller.pendingAsk == nil)
        queue.sync()
        #expect(queue.isEmpty)
    }

    @Test func escPicksTheCancelButton() {
        let controller = PickController(askRegistry: AskRegistry())
        let queue = AppDialogQueue()
        var answer: AppDialog.Answer?
        let run = queue.enqueue(.confirm("Close?"), controller: controller, open: { _ in }, then: { answer = $0 })
        queue.sync()
        NativeAsk.Slot.app(run).escape()
        #expect(answer == AppDialog.Answer(buttonID: "cancel"))
    }

    @Test func aLinkOpensAndKeepsTheDialogUp() {
        let controller = PickController(askRegistry: AskRegistry())
        let queue = AppDialogQueue()
        var opened: [String] = [], answered = false
        let about = AppDialog(title: "agterm", buttons: [ControlAskButton(id: "close", label: "Close")], defaultID: "close", cancelID: "close",
                              links: [AppDialog.Link(label: "Website", target: "https://agterm.com")])
        let run = queue.enqueue(about, controller: controller, open: { opened.append($0) }, then: { _ in answered = true })
        queue.sync()
        NativeAsk.Slot.app(run).answer(0)
        #expect(opened == ["https://agterm.com"] && !answered && queue.shown === run)
    }

    @Test func dialogsShowOneAtATimeAndTheNextOpensFromACompletion() {
        let controller = PickController(askRegistry: AskRegistry())
        let queue = AppDialogQueue()
        var order: [String] = []
        let first = queue.enqueue(.confirm("One?"), controller: controller, open: { _ in }, then: { _ in
            order.append("one")
            queue.enqueue(.notice("Three"), controller: controller, open: { _ in }, then: { _ in order.append("three") })
        })
        queue.enqueue(.confirm("Two?"), controller: controller, open: { _ in }, then: { _ in order.append("two") })
        queue.sync()
        NativeAsk.Slot.app(first).answer(1)
        queue.sync()
        NativeAsk.Slot.app(queue.shown!).answer(0)
        queue.sync()
        NativeAsk.Slot.app(queue.shown!).answer(0)
        #expect(order == ["one", "two", "three"])
    }

    @Test func aDialogTakenFromTheSlotOrAWindowClosingDismissesIt() {
        let controller = PickController(askRegistry: AskRegistry())
        let queue = AppDialogQueue()
        var answers: [String?] = []
        queue.enqueue(.confirm("One?"), controller: controller, open: { _ in }, then: { answers.append($0.buttonID) })
        queue.enqueue(.confirm("Two?"), controller: controller, open: { _ in }, then: { answers.append($0.buttonID ?? "none") })
        queue.sync()
        controller.cancelAsk()
        queue.sync()
        #expect(answers == [nil] && queue.shown != nil)
        queue.dismissAll()
        #expect(answers == [nil, "none"] && controller.pendingAsk == nil && queue.isEmpty)
    }

    @Test func controlClientsCannotReachAnAppDialog() {
        let controller = PickController(askRegistry: AskRegistry())
        let queue = AppDialogQueue()
        let run = queue.enqueue(.confirm("Close?"), controller: controller, open: { _ in }, then: { _ in })
        queue.sync()
        #expect(run.id.hasPrefix(AppDialogRun.idPrefix) && AskRegistry.shared.result(for: run.id) == nil)
    }
}
