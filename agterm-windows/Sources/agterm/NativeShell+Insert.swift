import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

// `insert`, as upstream's ControlServer+Insert does it: only into what the user is looking at in this window, now
extension NativeShell {
    func insertText(_ target: InsertTarget, text: String) async -> ControlResponse {
        if let refusal = insertRefusal() { return refused(refusal) }
        switch target {
        case .ask(let id): return insertIntoAsk(id, text: text)
        case .page(let id, let submit): return await insertIntoPage(id, text: text, submit: submit)
        }
    }

    private func insertRefusal() -> String? {
        guard GetForegroundWindow() == window else { return InsertRefusal.notKey }
        guard !switcher.isActive else { return InsertRefusal.switcherOpen }
        return nil
    }

    private func insertIntoAsk(_ id: String, text: String) -> ControlResponse {
        if let panel = [windowAskPanel, sessionAskPanel].compactMap({ $0 }).first(where: { $0.askID == id }) {
            // the palette is drawn over an ask and holds the keyboard while it is open
            guard paletteMode == nil, pickPalette == nil else { return refused(InsertRefusal.askNotOnTop) }
            return panel.insert(text)
        }
        let stores = [localStore] + servers.map(\.remote.store)
        let pending = stores.contains { $0.workspaces.contains { $0.sessions.contains { $0.askPending?.id == id } } }
        return refused(pending ? InsertRefusal.askNotOnTop : InsertRefusal.askNotPending)
    }

    // checked again after the preflight, which gives the user time to switch away
    private func insertablePage(_ id: Foundation.UUID) -> Result<PageOverlayFrame, InsertRefused> {
        if let refusal = insertRefusal() { return .failure(InsertRefused(refusal)) }
        guard dashboard == nil, windowAskPanel == nil, sessionAskPanel == nil, let selected,
              let (page, frame) = shownPage(selected), page.id == id, frame.shown else {
            return .failure(InsertRefused(InsertRefusal.pageNotOnTop))
        }
        // drawn over the window whoever holds the keyboard, and a page can take that back from its search field
        guard paletteMode == nil, pickPalette == nil else { return .failure(InsertRefused(InsertRefusal.paletteOpen)) }
        switch frame.loadState() {
        case .loaded: break
        case .loading: return .failure(InsertRefused(OverlayHtmlError.pageNotLoaded))
        case .failed: return .failure(InsertRefused(OverlayHtmlError.pageFailed(frame.loadError())))
        }
        guard frame.web?.webFocused == true else { return .failure(InsertRefused(InsertRefusal.noFocus)) }
        return .success(frame)
    }

    private func insertIntoPage(_ id: Foundation.UUID, text: String, submit: Bool) async -> ControlResponse {
        guard !AskInputForm.hasForbiddenControls(text, mode: .multiline) else { return refused(InsertRefusal.controlCharacters) }
        let frame: PageOverlayFrame
        switch insertablePage(id) {
        case .failure(let refusal): return refused(refusal.message)
        case .success(let found): frame = found
        }
        let token = UUID().uuidString
        guard let reply = await frame.web?.execute(WindowsPageInsert.preflight(text: text, token: token), within: WindowsPageInsert.deadline),
              let check = WindowsPageInsert.answer(reply).flatMap(WindowsPageInsert.Check.init(rawValue:)) else {
            return refused(OverlayHtmlError.pageNoAnswer)
        }
        if let refusal = WindowsPageInsert.refusal(check) { return refused(refusal) }
        // a refusal from here on drops the preflight's guard first, so it cannot cancel what the user types next
        let release = { _ = await frame.web?.execute(WindowsPageInsert.release(token: token), within: WindowsPageInsert.deadline) }
        // focus can move inside the page while the preflight answers; the preflight's guard cancels the typing if it
        // moves after this recheck too
        guard WindowsPageInsert.answer(await frame.web?.execute(WindowsPageInsert.recheck(token: token), within: WindowsPageInsert.deadline) ?? nil) == "ready" else {
            await release()
            return refused(InsertRefusal.noFocus)
        }
        // the window, the page on top and its keyboard are checked last, with no wait between this and the typing
        switch insertablePage(id) {
        case .failure(let refusal): await release(); return refused(refusal.message)
        case .success(let current): guard current === frame else { await release(); return refused(InsertRefusal.noFocus) }
        }
        let typing = WindowsPageInsert.typing(text)
        guard case .some(.some) = await frame.web?.devtools(typing.method, params: typing.params, within: WindowsPageInsert.deadline) else {
            await release()
            return InsertOutcome.unconfirmedResponse
        }
        let verify = WindowsPageInsert.verify(token: token, guardReturn: submit)
        let verdict = WindowsPageInsert.answer(await frame.web?.execute(verify, within: WindowsPageInsert.deadline) ?? nil)
        switch verdict {
        case "confirmed": return submit ? await pressReturn(id, in: frame, token: token) : ControlResponse(ok: true)
        case "blocked": return refused(InsertRefusal.noFocus)  // the guard cancelled it, so nothing was typed
        default: await release(); return InsertOutcome.unconfirmedResponse
        }
    }

    /// pressReturn presses Return in the page's field once it holds the text, after checking again that the window, the
    /// page on top and its keyboard are what the text went into, as upstream's `insert.submit` does. Each step here waits on
    /// the page, which a Mac's synchronous key press does not, so the page's scripts can move focus meanwhile: the guard
    /// `verify` left under `token` cancels a Return that lands anywhere but the field that took the text. Nothing else is
    /// read back: the page may close or navigate on it.
    private func pressReturn(_ id: Foundation.UUID, in frame: PageOverlayFrame, token: String) async -> ControlResponse {
        let release = { _ = await frame.web?.execute(WindowsPageInsert.release(token: token), within: WindowsPageInsert.deadline) }
        switch insertablePage(id) {
        case .failure(let refusal): await release(); return InsertOutcome.unsubmittedResponse(refusal.message)
        case .success(let current):
            guard current === frame else { await release(); return InsertOutcome.unsubmittedResponse(InsertRefusal.noFocus) }
        }
        // a reload or navigation since `verify` took the guard with the field: a Return now would land unchecked. One that
        // falls between this check and the key-down is not caught (DevTools' key event names no document); `returned`
        // then answers lost and the insert reports it unconfirmed
        guard WindowsPageInsert.answer(await frame.web?.execute(WindowsPageInsert.armed(token: token), within: WindowsPageInsert.deadline) ?? nil)
            == "armed" else { await release(); return InsertOutcome.unsubmittedResponse(InsertRefusal.noFocus) }
        let keys = WindowsPageInsert.returnKeys
        switch await frame.web?.devtools(keys.method, params: keys.params[0], within: WindowsPageInsert.deadline) {
        case nil: await release(); return InsertOutcome.unconfirmedResponse  // no answer in time: the key may have gone in
        case .some(nil): await release(); return InsertOutcome.unsubmittedResponse("the page did not take the key")
        case .some(.some): break
        }
        switch WindowsPageInsert.answer(await frame.web?.execute(WindowsPageInsert.returned(token: token), within: WindowsPageInsert.deadline) ?? nil) {
        // pressed: it reached the field, the page then navigating on it or not (a form's submit)
        case "pressed": break
        // cancelled before the page acted on it; no key-up follows, so nothing acts on that either
        case "blocked": return InsertOutcome.unsubmittedResponse(InsertRefusal.noFocus)
        // lost (the guard went with a navigation that came before the key, which then met another document unchecked),
        // unseen (a page's own capture listener stopped it first) or no answer in time: the key may have done its work
        default: return InsertOutcome.unconfirmedResponse
        }
        // the key-down pressed Return; a lost key-up changes nothing the caller acts on
        _ = await frame.web?.devtools(keys.method, params: keys.params[1], within: WindowsPageInsert.deadline)
        return ControlResponse(ok: true)
    }

    private func refused(_ error: String) -> ControlResponse { ControlResponse(ok: false, error: error) }
}

struct InsertRefused: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}
