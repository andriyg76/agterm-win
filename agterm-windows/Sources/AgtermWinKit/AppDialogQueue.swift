import Foundation
import agtermCore

/// AppDialogRun is one Terminal-style app dialog: queued, then shown in the window modal slot until answered.
/// It is never registered in `AskRegistry`, so `ask result` and `ask cancel` refuse it as an unknown ask.
@MainActor
public final class AppDialogRun {
    public static let idPrefix = "app-"

    public let id: String
    /// dialog is the dialog shown; only its footnote changes while it is up (`AppDialogQueue`'s callers redraw).
    public var dialog: AppDialog
    let controller: PickController
    let open: (String) -> Void
    private var completion: ((AppDialog.Answer) -> Void)?
    public fileprivate(set) var opened = false
    /// rows are the dialog's rows as the panel has them now.
    public var rows: DialogRows
    /// changed runs after a row's value changes in the panel, with the row as it is now, and answers the rows as they
    /// read after the change, nil when only that value changed.
    public var changed: ((AppDialog.Row) -> [AppDialog.Row]?)?
    /// secret is a secret dialog's sealed answer, which the panel puts here just before it answers; the app owns its type.
    public var secret: AnyObject?

    init(dialog: AppDialog, controller: PickController, open: @escaping (String) -> Void, then: @escaping (AppDialog.Answer) -> Void) {
        id = Self.idPrefix + UUID().uuidString
        self.dialog = dialog
        self.controller = controller
        self.open = open
        rows = DialogRows(dialog.rows, focus: dialog.focusRow)
        completion = then
    }

    /// press applies a key to the rows and reports a changed value; `unhandled` leaves the key to the buttons.
    public func press(_ key: DialogRows.Key) -> DialogRows.Outcome {
        report(rows.press(key))
    }

    /// set gives the row at `index` `value`, as a click on it does.
    public func set(_ index: Int, _ value: Int) -> DialogRows.Outcome {
        report(rows.set(index, value))
    }

    private func report(_ outcome: DialogRows.Outcome) -> DialogRows.Outcome {
        if case .changed(let index) = outcome, let now = changed?(rows.rows[index]) { rows.replace(now) }
        return outcome
    }

    public var finished: Bool { completion == nil }
    var shown: Bool { opened && controller.pendingAsk?.id == id }

    /// finish runs the completion once; a later call does nothing.
    func finish(_ answer: AppDialog.Answer) {
        guard let completion else { return }
        self.completion = nil
        completion(answer)
    }

    /// answer is a button press in the panel: a link opens and leaves the dialog up, any other button answers.
    func answer(_ index: Int) {
        guard shown else { return }
        if let target = dialog.link(atAskButton: index) {
            open(target)
            return
        }
        guard let ask = controller.pendingAsk, let result = ask.answer(buttonAt: index, draft: controller.askDraft) else { return }
        controller.resolveAsk(result)
        finish(dialog.answer(result, rows: rows.values))
    }

    func escape() {
        guard shown else { return }
        controller.escapeAsk()
        finish(dialog.answer(ControlAskResult(result: .escaped)))
    }
}

/// AppDialogQueue holds a window's Terminal-style app dialogs. One shows at a time, in the window modal slot once it is
/// free, so a control pick or ask already up is answered first; a control pick or ask then waits behind it.
@MainActor
public final class AppDialogQueue {
    public private(set) var runs: [AppDialogRun] = []

    public init() {}

    public var shown: AppDialogRun? { runs.first { $0.shown } }
    public var isEmpty: Bool { runs.isEmpty }

    /// enqueue adds `dialog`; `sync` shows it when its turn comes. `then` runs once, with the answer or a dismissal.
    @discardableResult
    public func enqueue(_ dialog: AppDialog, controller: PickController, open: @escaping (String) -> Void,
                        changed: ((AppDialog.Row) -> [AppDialog.Row]?)? = nil, then: @escaping (AppDialog.Answer) -> Void) -> AppDialogRun {
        let run = AppDialogRun(dialog: dialog, controller: controller, open: open, then: then)
        run.changed = changed
        runs.append(run)
        return run
    }

    /// sync dismisses a shown dialog whose ask left the slot unanswered, then opens the next once the slot is free.
    public func sync() {
        for run in runs where run.opened && !run.shown { run.finish(AppDialog.Answer(buttonID: nil)) }
        runs.removeAll(where: \.finished)
        guard let next = runs.first, !next.opened, !next.controller.modalPending else { return }
        if next.controller.openAsk(next.dialog.ask(id: next.id)) { next.opened = true }
    }

    /// dismiss takes `run` down unanswered, shown or still waiting its turn; `sync` then opens the next.
    public func dismiss(_ run: AppDialogRun) {
        if run.shown { run.controller.cancelAsk() }
        run.finish(AppDialog.Answer(buttonID: nil))
        runs.removeAll(where: \.finished)
    }

    /// dismissAll ends every dialog unanswered, for a window going away.
    public func dismissAll() {
        let ending = runs
        runs = []
        for run in ending {
            if run.shown { run.controller.cancelAsk() }
            run.finish(AppDialog.Answer(buttonID: nil))
        }
    }
}
