import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// App dialogs, drawn as Settings ▸ Interface ▸ Dialog style says (#311): the classic card, or an ask over the content of
/// the window they belong to. Settings has no content area of its own, so its dialogs and those with no agterm window
/// stay classic.
extension NativeShell {
    /// present shows `dialog` and runs `then` once it is answered. A minimized window is restored first, so the dialog is
    /// never out of sight.
    func present(_ dialog: AppDialog, changed: ((AppDialog.Row) -> Void)? = nil, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        _ = presentDismissible(dialog, changed: changed, then: then)
    }

    /// presentDismissible is `present` that returns what takes the dialog down unanswered, `then` running with no button.
    /// `changed` runs as the user changes one of the dialog's rows, before the answer.
    func presentDismissible(_ dialog: AppDialog, changed: ((AppDialog.Row) -> Void)? = nil,
                            then: @escaping (AppDialog.Answer) -> Void) -> () -> Void {
        guard settings.interface.dialog == .terminal, let window else {
            let owner = window
            let token = AppDialogs.nextToken()
            let card = AppDialogs.Dismissal()
            MainQueue.modal {
                then(card.dismissed ? AppDialog.Answer(buttonID: nil) : AppDialogs.classic(dialog, owner: owner, token: token, changed: changed))
            }
            return {
                card.dismissed = true
                nt_ask_dialog_close(token)
            }
        }
        if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
        let run = appDialogs.enqueue(dialog, controller: pickController, open: { AppDialogs.open($0, owner: window) }, changed: changed,
                                     then: then)
        interactionsChanged(follow: false)
        return { [weak self] in
            guard let self else { return }
            appDialogs.dismiss(run)
            interactionsChanged(follow: false)
        }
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
    static func classic(_ dialog: AppDialog, owner: HWND?, token: Int32 = 0, changed: ((AppDialog.Row) -> Void)? = nil) -> AppDialog.Answer {
        if !dialog.rows.isEmpty { return classicRows(dialog, owner: owner, token: token, changed: changed) }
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

    /// RowChanges carries a row dialog's `changed` through the card's C callback.
    private final class RowChanges {
        var rows: [AppDialog.Row]
        let changed: ((AppDialog.Row) -> Void)?

        init(rows: [AppDialog.Row], changed: ((AppDialog.Row) -> Void)?) {
            self.rows = rows
            self.changed = changed
        }
    }

    /// classicRows runs a dialog with rows as the card, its links and other forms aside: the onboarding's steps have none.
    private static func classicRows(_ dialog: AppDialog, owner: HWND?, token: Int32, changed: ((AppDialog.Row) -> Void)?) -> AppDialog.Answer {
        let arena = WideArena()
        let labels = dialog.buttons.map { Array($0.label.utf16) + [0] }
        let box = RowChanges(rows: dialog.rows, changed: changed)
        let callback: nt_dialog_row_changed = { context, row, value in
            guard let context else { return }
            let box = Unmanaged<RowChanges>.fromOpaque(context).takeUnretainedValue()
            guard box.rows.indices.contains(Int(row)) else { return }
            box.rows[Int(row)].value = Int(value)
            box.changed?(box.rows[Int(row)])
        }
        var rows = dialog.rows.map { row in
            nt_dialog_row(kind: row.kind == .segments ? 0 : row.kind == .list ? 1 : 2, label: arena.string(row.label),
                          detail: row.detail.map(arena.string), options: arena.list(row.options), optionCount: Int32(row.options.count),
                          value: Int32(row.value), enabled: row.enabled ? 1 : 0)
        }
        let picked = withExtendedLifetime(box) {
            withWideStrings(labels) { buttons in
                nt_ask_dialog_rows(UnsafeMutableRawPointer(owner), arena.string(dialog.caption),
                                   dialog.message == nil ? nil : arena.string(dialog.title), arena.string(dialog.message ?? dialog.title),
                                   buttons, Int32(labels.count), Int32(dialog.defaultIndex), Int32(dialog.cancelIndex), &rows, Int32(rows.count),
                                   callback, Unmanaged.passUnretained(box).toOpaque(), dialog.placement == .aside ? 1 : 0,
                                   dialog.footnote.map(arena.string), token)
            }
        }
        withExtendedLifetime(arena) {}
        return dialog.classicAnswer(picked: Int(picked), rowValues: rows.map { Int($0.value) })
    }

    /// WideArena holds NUL-terminated UTF-16 copies for a C call, freed with it.
    private final class WideArena {
        private var strings: [UnsafeMutablePointer<UInt16>] = []
        private var lists: [UnsafeMutablePointer<UnsafePointer<UInt16>?>] = []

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
