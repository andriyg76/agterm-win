import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// App dialogs, drawn as Settings ▸ Interface ▸ Dialog style says (#311): the classic card, or an ask over the content of
/// the window they belong to. Settings has no content area of its own, so its dialogs and those with no agterm window
/// stay classic.
extension NativeShell {
    /// present shows `dialog` and runs `then` with the answer: at once for the classic card, once answered for the
    /// terminal style. A minimized window is restored first, so the dialog is never out of sight.
    func present(_ dialog: AppDialog, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        guard settings.interface.dialog == .terminal, let window else {
            then(AppDialogs.classic(dialog, owner: window))
            return
        }
        if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
        appDialogs.enqueue(dialog, controller: pickController, open: { AppDialogs.open($0, owner: window) }, then: then)
        interactionsChanged(follow: false)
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
            then(classic(dialog, owner: owner))
        }
    }

    /// classic runs `dialog` as the modal card.
    static func classic(_ dialog: AppDialog, owner: HWND?) -> AppDialog.Answer {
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
        let picked = withWideStrings(labels) { buttons in
            // an empty array may lend no base address, and the card ignores a list of count 0
            withWideStrings(choices.isEmpty ? [[0]] : choices) { choiceLabels in
                withOptionalWide(check) { check in
                    withOptionalWide(field) { field in
                        withOptionalWide(instruction) { instruction in
                            withOptionalIDs(classicIDs) { ids in
                                nt_ask_dialog(UnsafeMutableRawPointer(owner), Array(dialog.caption.utf16) + [0], instruction,
                                              content, buttons, ids, Int32(labels.count), Int32(dialog.defaultIndex),
                                              Int32(dialog.cancelIndex), Int32(dialog.destructiveIndex), check, &checked, field, &text,
                                              Int32(text.count), choiceLabels, Int32(choices.count), &choice)
                            }
                        }
                    }
                }
            }
        }
        return dialog.classicAnswer(picked: Int(picked), checked: checked != 0, text: String(decodingCString: text, as: UTF16.self),
                                    choice: Int(choice))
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
