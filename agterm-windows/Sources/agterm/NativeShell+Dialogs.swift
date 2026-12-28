import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// App dialogs, drawn as Settings ▸ Interface ▸ Dialog style says (#311): the classic card, or an ask over the content of
/// the window they belong to. Settings has no content area of its own, so its dialogs and those with no agterm window
/// stay classic.
extension NativeShell {
    /// trialDialogStyle is the style the look step is trying, which every dialog takes until Next keeps it in the settings
    /// or Skip drops it.
    static var trialDialogStyle: DialogStyle?

    /// shownDialogStyle is the style a dialog opens in now.
    var shownDialogStyle: DialogStyle { Self.trialDialogStyle ?? settings.interface.dialog }

    /// present shows `dialog` and runs `then` once it is answered. A minimized window is restored first, so the dialog is
    /// never out of sight.
    func present(_ dialog: AppDialog, changed: ((AppDialog.Row) -> [AppDialog.Row]?)? = nil, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        _ = presentDismissible(dialog, changed: changed, then: then)
    }

    /// presentDismissible is `present` that returns what takes the dialog down unanswered, `then` running with no button.
    /// `changed` runs as the user changes one of the dialog's rows, before the answer.
    func presentDismissible(_ dialog: AppDialog, changed: ((AppDialog.Row) -> [AppDialog.Row]?)? = nil,
                            then: @escaping (AppDialog.Answer) -> Void) -> () -> Void {
        presentLive(dialog, changed: changed, then: then).dismiss
    }

    /// LiveDialog is a dialog on its way or on screen: `dismiss` takes it down unanswered, and `resetRows` gives it the rows
    /// a function makes of the values its rows have now, as a list that fills in after the dialog opened does.
    struct LiveDialog {
        let dismiss: () -> Void
        let resetRows: (@escaping ([String: Int]) -> [AppDialog.Row]) -> Void
    }

    func presentLive(_ dialog: AppDialog, changed: ((AppDialog.Row) -> [AppDialog.Row]?)? = nil,
                     then: @escaping (AppDialog.Answer) -> Void) -> LiveDialog {
        guard shownDialogStyle == .terminal, let window else {
            let owner = window
            let token = AppDialogs.nextToken()
            let card = AppDialogs.Dismissal()
            MainQueue.modal {
                then(card.dismissed ? AppDialog.Answer(buttonID: nil) : AppDialogs.classic(dialog, owner: owner, token: token, changed: changed))
            }
            return LiveDialog(dismiss: {
                card.dismissed = true
                AppDialogs.pendingRows[token] = nil
                nt_ask_dialog_close(token)
            }, resetRows: { AppDialogs.resetRows(token: token, $0) })
        }
        if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
        let run = appDialogs.enqueue(dialog, controller: pickController, open: { AppDialogs.open($0, owner: window) }, changed: changed,
                                     then: then)
        interactionsChanged(follow: false)
        return LiveDialog(dismiss: { [weak self] in
            guard let self else { return }
            appDialogs.dismiss(run)
            interactionsChanged(follow: false)
        }, resetRows: { [weak self] make in
            guard let self, !run.finished else { return }
            run.rows.replace(make(run.rows.values))
            interactionsChanged(follow: false)
        })
    }

    /// windowSlot is what the window modal slot shows: the app dialog in it, else a control ask.
    var windowSlot: NativeAsk.Slot {
        appDialogs.shown.map(NativeAsk.Slot.app) ?? .window(pickController)
    }
}

@MainActor
enum AppDialogs {
    /// present shows `dialog` over the agterm window `owner` sits in, else as the classic card.
    static func present(_ dialog: AppDialog, owner: HWND?, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        let root = owner.flatMap { GetAncestor($0, UINT(GA_ROOT)) }
        if let root, let shell = NativeApp.shells.first(where: { $0.window == root }) {
            shell.present(dialog, then: then)
        } else {
            MainQueue.modal { then(classic(dialog, owner: owner)) }
        }
    }

    /// Dismissal marks a card taken down before its turn to open came.
    final class Dismissal {
        var dismissed = false
    }

    private static var tokens: Int32 = 0

    /// nextToken names a card for `nt_ask_dialog_close`; 0 names none.
    static func nextToken() -> Int32 {
        tokens = tokens == Int32.max ? 1 : tokens + 1
        return tokens
    }

    /// classic runs `dialog` as the modal card; `token` lets `nt_ask_dialog_close` take it down unanswered.
    static func classic(_ dialog: AppDialog, owner: HWND?, token: Int32 = 0, changed: ((AppDialog.Row) -> [AppDialog.Row]?)? = nil) -> AppDialog.Answer {
        // only the rows card draws a footnote, so an onboarding step without rows takes it too
        let plain = dialog.check == nil && dialog.field == nil && dialog.choices == nil && dialog.qr == nil && dialog.staleQR == nil
            && dialog.destructiveID == nil && dialog.classicIDs == nil
        if !dialog.rows.isEmpty || (dialog.footnote != nil && plain) {
            return classicRows(dialog, owner: owner, token: token, changed: changed)
        }
        let labels = dialog.buttons.map { Array($0.label.utf16) + [0] }
        let check = dialog.check.map { Array($0.utf16) + [0] }
        let field = dialog.field.map { Array($0.value.utf16) + [0] }
        // a title alone is the card's text, as MessageBoxW shows it and the integration tests read it
        let instruction = dialog.message == nil ? nil : Array(dialog.title.utf16) + [0]
        let content = Array((dialog.message ?? dialog.title).utf16) + [0]
        var text = [UInt16](repeating: 0, count: 1024)
        var checked: Int32 = 0
        let classicIDs = dialog.classicIDs
        let choices = (dialog.choices?.choices ?? []).map { Array($0.label.utf16) + [0] }
        var choice = Int32(dialog.classicChoice)
        let qr = dialog.qr ?? []
        let modules = qr.flatMap { $0.map { UInt8($0 ? 1 : 0) } }
        let qrText = dialog.staleQR.map { Array($0.text.utf16) + [0] }
        let qrNotice = dialog.staleQR.map { Array($0.notice.utf16) + [0] }
        let staleButtons = dialog.buttons.indices.reduce(UInt32(0)) { mask, index in
            dialog.staleQR?.disables.contains(dialog.buttons[index].id) == true ? mask | 1 << UInt32(index) : mask
        }
        let picked = modules.withUnsafeBufferPointer { qrModules in withWideStrings(labels) { buttons in
            // an empty array may lend no base address, and the card ignores a list of count 0
            withWideStrings(choices.isEmpty ? [[0]] : choices) { choiceLabels in
                withOptionalWide(check) { check in
                    withOptionalWide(field) { field in
                        withOptionalWide(instruction) { instruction in withOptionalWide(qrText) { qrText in withOptionalWide(qrNotice) { qrNotice in
                            withOptionalIDs(classicIDs) { ids in
                                nt_ask_dialog(UnsafeMutableRawPointer(owner), Array(dialog.caption.utf16) + [0], instruction,
                                              content, buttons, ids, Int32(labels.count), Int32(dialog.defaultIndex),
                                              Int32(dialog.cancelIndex), Int32(dialog.destructiveIndex), check, &checked, field, &text,
                                              Int32(text.count), choiceLabels, Int32(choices.count), &choice,
                                              modules.isEmpty ? nil : qrModules.baseAddress, Int32(qr.count), qrText, qrNotice,
                                              staleButtons, token)
                            }
                        } } }
                    }
                }
            }
        } }
        return dialog.classicAnswer(picked: Int(picked), checked: checked != 0, text: String(decodingCString: text, as: UTF16.self),
                                    choice: Int(choice))
    }

    /// RowCard is a row dialog's card while it is open: its rows as the user has set them, the C copies the card reads,
    /// and the `changed` that the card's callback carries.
    private final class RowCard {
        var rows: [AppDialog.Row]
        let changed: ((AppDialog.Row) -> [AppDialog.Row]?)?
        private(set) var native: UnsafeMutablePointer<nt_dialog_row>?
        private var arenas: [WideArena] = []

        init(rows: [AppDialog.Row], changed: ((AppDialog.Row) -> [AppDialog.Row]?)?) {
            self.rows = rows
            self.changed = changed
            native = copy(rows)
        }

        /// copy makes the card's C rows for `rows`, kept with every earlier copy until the card goes, since a reset hands
        /// the card new ones while it may still be reading the old.
        func copy(_ rows: [AppDialog.Row]) -> UnsafeMutablePointer<nt_dialog_row> {
            let arena = WideArena()
            arenas.append(arena)
            let native = UnsafeMutablePointer<nt_dialog_row>.allocate(capacity: max(rows.count, 1))
            for (index, row) in rows.enumerated() {
                native[index] = nt_dialog_row(kind: row.kind == .segments ? 0 : row.kind == .list ? 1 : 2, label: arena.string(row.label),
                                              detail: row.detail.map(arena.string), options: arena.list(row.options),
                                              optionCount: Int32(row.options.count), value: Int32(row.value), enabled: row.enabled ? 1 : 0,
                                              hidden: row.hidden ? 1 : 0)
            }
            arena.retain(native)
            return native
        }
    }

    /// openRowCards are the row cards on screen by token, for `resetRows`; `pendingRows` the resets of cards not open yet.
    private static var openRowCards: [Int32: RowCard] = [:]
    static var pendingRows: [Int32: ([String: Int]) -> [AppDialog.Row]] = [:]

    private static func values(_ rows: [AppDialog.Row]) -> [String: Int] {
        Dictionary(rows.map { ($0.id, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    /// resetRows gives the card `token` names the rows `make` returns for the values its rows have now, as a dialog whose
    /// list fills in after it opened does; a card still waiting for its turn takes them as it opens.
    static func resetRows(token: Int32, _ make: @escaping ([String: Int]) -> [AppDialog.Row]) {
        guard let card = openRowCards[token] else {
            pendingRows[token] = make
            return
        }
        let rows = make(values(card.rows))
        card.rows = rows
        nt_ask_dialog_rows_reset(token, card.copy(rows), Int32(rows.count))
    }

    /// classicRows runs a dialog with rows as the card, its links and other forms aside: the onboarding's steps have none.
    private static func classicRows(_ dialog: AppDialog, owner: HWND?, token: Int32, changed: ((AppDialog.Row) -> [AppDialog.Row]?)?) -> AppDialog.Answer {
        let arena = WideArena()
        let labels = dialog.buttons.map { Array($0.label.utf16) + [0] }
        let pending = token == 0 ? nil : pendingRows.removeValue(forKey: token)
        let card = RowCard(rows: pending.map { $0(values(dialog.rows)) } ?? dialog.rows, changed: changed)
        let callback: nt_dialog_row_changed = { context, row, value in
            guard let context else { return }
            let card = Unmanaged<RowCard>.fromOpaque(context).takeUnretainedValue()
            guard card.rows.indices.contains(Int(row)) else { return }
            card.rows[Int(row)].value = Int(value)
            guard let now = card.changed?(card.rows[Int(row)]) else { return }
            // the card is still in the control's notification: its rows take the new wording and values from here
            for (index, updated) in now.enumerated() where card.rows.indices.contains(index) && card.rows[index] != updated {
                Array(updated.label.utf16 + [0]).withUnsafeBufferPointer { label in
                    nt_dialog_row_update(Int32(index), label.baseAddress, Int32(updated.value), updated.hidden ? 1 : 0)
                }
            }
            card.rows = now
        }
        if token != 0 { openRowCards[token] = card }
        defer { if token != 0 { openRowCards[token] = nil } }
        let picked = withExtendedLifetime(card) {
            withWideStrings(labels) { buttons in
                nt_ask_dialog_rows(UnsafeMutableRawPointer(owner), arena.string(dialog.caption),
                                   dialog.message == nil ? nil : arena.string(dialog.title), arena.string(dialog.message ?? dialog.title),
                                   buttons, Int32(labels.count), Int32(dialog.defaultIndex), Int32(dialog.cancelIndex), card.native,
                                   Int32(card.rows.count), callback, Unmanaged.passUnretained(card).toOpaque(), dialog.placement == .aside ? 1 : 0,
                                   dialog.footnote.map(arena.string), token,
                                   Int32(dialog.focusRow.flatMap { id in card.rows.firstIndex { $0.id == id } } ?? -1))
            }
        }
        withExtendedLifetime(arena) {}
        var answered = dialog
        answered.rows = card.rows
        return answered.classicAnswer(picked: Int(picked), rowValues: card.rows.map(\.value))
    }

    /// WideArena holds NUL-terminated UTF-16 copies for a C call, freed with it.
    private final class WideArena {
        private var strings: [UnsafeMutablePointer<UInt16>] = []
        private var lists: [UnsafeMutablePointer<UnsafePointer<UInt16>?>] = []
        private var rows: [UnsafeMutablePointer<nt_dialog_row>] = []

        func retain(_ rows: UnsafeMutablePointer<nt_dialog_row>) { self.rows.append(rows) }

        func string(_ text: String) -> UnsafePointer<UInt16> {
            let units = Array(text.utf16) + [0]
            let copy = UnsafeMutablePointer<UInt16>.allocate(capacity: units.count)
            copy.initialize(from: units, count: units.count)
            strings.append(copy)
            return UnsafePointer(copy)
        }

        func list(_ texts: [String]) -> UnsafePointer<UnsafePointer<UInt16>?> {
            let array = UnsafeMutablePointer<UnsafePointer<UInt16>?>.allocate(capacity: texts.count + 1)
            for (index, text) in texts.enumerated() { array[index] = string(text) }
            array[texts.count] = nil
            lists.append(array)
            return UnsafePointer(array)
        }

        deinit {
            strings.forEach { $0.deallocate() }
            lists.forEach { $0.deallocate() }
            rows.forEach { $0.deallocate() }
        }
    }

    /// open opens a link target, a URL or a path, as the classic card's link buttons do.
    static func open(_ target: String, owner: HWND?) {
        _ = ShellExecuteW(owner, Array("open".utf16) + [0], Array(target.utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }

    private static func withOptionalIDs<Result>(_ ids: [Int32]?, _ body: (UnsafePointer<Int32>?) -> Result) -> Result {
        guard let ids else { return body(nil) }
        return ids.withUnsafeBufferPointer { body($0.baseAddress) }
    }

    private static func withOptionalWide<Result>(_ text: [UInt16]?, _ body: (UnsafePointer<UInt16>?) -> Result) -> Result {
        guard let text else { return body(nil) }
        return text.withUnsafeBufferPointer { body($0.baseAddress) }
    }
}
