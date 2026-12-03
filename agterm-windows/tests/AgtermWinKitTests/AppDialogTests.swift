import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct AppDialogTests {
    @Test func aConfirmationDefaultsToCancelAndMarksItsActionDestructive() {
        let dialog = AppDialog.confirm("Delete window One?", action: "Delete")
        #expect(dialog.buttons.map(\.label) == ["Delete", "Cancel"])
        #expect(dialog.defaultIndex == 1 && dialog.cancelIndex == 1 && dialog.destructiveIndex == 0)
        #expect(dialog.classicAnswer(picked: 0).buttonID == "ok")
        #expect(dialog.classicAnswer(picked: -1).buttonID == nil)
    }

    @Test func aChoiceWithoutCancelRefusesEsc() {
        let dialog = AppDialog(title: "Allow?", buttons: [ControlAskButton(id: "allow", label: "Allow"), ControlAskButton(id: "deny", label: "Deny")])
        #expect(dialog.cancelIndex == -1 && dialog.destructiveIndex == -1 && dialog.defaultIndex == 0)
        #expect(dialog.ask(id: "a").cancelID == nil)
        #expect(dialog.answer(ControlAskResult(result: .escaped)).buttonID == nil)
    }

    @Test func theAskAnswersLikeTheCard() {
        let dialog = AppDialog.confirm("Close?")
        let ask = dialog.ask(id: "app-1")
        #expect(ask.style == .terminal && ask.defaultID == "cancel" && ask.destructiveID == "ok" && ask.cancelID == "cancel")
        #expect(dialog.answer(ask.answer(buttonAt: 0, draft: nil)!).buttonID == "ok")
        #expect(dialog.answer(ask.answer(buttonAt: 1, draft: nil)!).buttonID == "cancel")
        #expect(dialog.answer(ControlAskResult(result: .cancelled)).buttonID == nil)
    }

    @Test func theCheckBoxIsAOneItemList() {
        let dialog = AppDialog(title: "Quit?", buttons: [ControlAskButton(id: "quit", label: "Quit"), ControlAskButton(id: "cancel", label: "Cancel")],
                               cancelID: "cancel", check: "Don't ask again")
        let ask = dialog.ask(id: "q")
        var draft = AskDraft(form: ask.form)
        #expect(dialog.answer(ask.answer(buttonAt: 0, draft: draft)!) == AppDialog.Answer(buttonID: "quit", checked: false))
        draft.toggleCursor()
        #expect(dialog.answer(ask.answer(buttonAt: 0, draft: draft)!) == AppDialog.Answer(buttonID: "quit", checked: true))
    }

    @Test func aPromptAnswersWithItsText() {
        let dialog = AppDialog.prompt(caption: "Rename Window", label: "Window name:", initial: "One")
        let ask = dialog.ask(id: "r")
        var draft = AskDraft(form: ask.form)
        #expect(draft.text == "One")
        draft.text = "Two"
        #expect(dialog.answer(ask.answer(buttonAt: 0, draft: draft)!) == AppDialog.Answer(buttonID: "ok", text: "Two"))
        #expect(dialog.classicAnswer(picked: 0, text: "Three").text == "Three")
    }

    @Test func linksComeFirstAndOpenInsteadOfAnswering() {
        let dialog = AppDialog(caption: "About agterm", title: "agterm 1.0", buttons: [ControlAskButton(id: "close", label: "Close")],
                               defaultID: "close", cancelID: "close",
                               links: [AppDialog.Link(label: "Website", target: "https://agterm.com"), AppDialog.Link(label: "GitHub", target: "https://github.com")])
        let ask = dialog.ask(id: "about")
        #expect(ask.buttons.map(\.label) == ["Website", "GitHub", "Close"])
        #expect(dialog.link(atAskButton: 1) == "https://github.com" && dialog.link(atAskButton: 2) == nil)
        #expect(dialog.answer(ask.answer(buttonAt: 2, draft: nil)!).buttonID == "close")
    }

    @Test func theStyleIsStoredOnlyWhenItIsNotTheDefault() throws {
        var settings = InterfaceSettings()
        #expect(settings.dialog == .classic && settings.dialogStyle == nil)
        settings.dialog = .terminal
        let decoded = try JSONDecoder().decode(InterfaceSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.dialog == .terminal)
        settings.dialog = .classic
        #expect(settings.dialogStyle == nil)
    }
}

extension AppDialogTests {
    @Test func theMessageBoxPresetsKeepMessageBoxIDs() {
        #expect(AppDialog.confirm("Delete?").classicIDs == [1, 2])
        #expect(AppDialog.notice("Done").classicIDs == [1])
        #expect(AppDialog(title: "Pick", buttons: [ControlAskButton(id: "ok", label: "OK")]).classicIDs == nil)
    }
}
