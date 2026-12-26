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
        guard frame.web.webFocused else { return .failure(InsertRefused(InsertRefusal.noFocus)) }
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
        guard let reply = await frame.web.execute(WindowsPageInsert.preflight(text: text, token: token), within: WindowsPageInsert.deadline),
              let check = WindowsPageInsert.answer(reply).flatMap(WindowsPageInsert.Check.init(rawValue:)) else {
            return refused(OverlayHtmlError.pageNoAnswer)
        }
        if let refusal = WindowsPageInsert.refusal(check) { return refused(refusal) }
        // a refusal from here on drops the preflight's guard first, so it cannot cancel what the user types next
        let release = { _ = await frame.web.execute(WindowsPageInsert.release(token: token), within: WindowsPageInsert.deadline) }
        // focus can move inside the page while the preflight answers; the preflight's guard cancels the typing if it
        // moves after this recheck too
        guard WindowsPageInsert.answer(await frame.web.execute(WindowsPageInsert.recheck(token: token), within: WindowsPageInsert.deadline) ?? nil) == "ready" else {
            await release()
            return refused(InsertRefusal.noFocus)
        }
        // the window, the page on top and its keyboard are checked last, with no wait between this and the typing
        switch insertablePage(id) {
        case .failure(let refusal): await release(); return refused(refusal.message)
        case .success(let current): guard current === frame else { await release(); return refused(InsertRefusal.noFocus) }
        }
        let typing = WindowsPageInsert.typing(text)
        guard case .some(.some) = await frame.web.devtools(typing.method, params: typing.params, within: WindowsPageInsert.deadline) else {
            await release()
            return InsertOutcome.unconfirmedResponse
        }
        let verdict = WindowsPageInsert.answer(await frame.web.execute(WindowsPageInsert.verify(token: token), within: WindowsPageInsert.deadline) ?? nil)
        switch verdict {
        case "confirmed": return submit ? await pressReturn(id, in: frame) : ControlResponse(ok: true)
        case "blocked": return refused(InsertRefusal.noFocus)  // the guard cancelled it, so nothing was typed
        default: await release(); return InsertOutcome.unconfirmedResponse
        }
    }

    /// pressReturn presses Return in the page's field once it holds the text, after checking again that the window, the
    /// page on top and its keyboard are what the text went into, as upstream's `insert.submit` does. Nothing is read back:
    /// the page may close or navigate on it.
    private func pressReturn(_ id: Foundation.UUID, in frame: PageOverlayFrame) async -> ControlResponse {
        switch insertablePage(id) {
        case .failure(let refusal): return InsertOutcome.unsubmittedResponse(refusal.message)
        case .success(let current): guard current === frame else { return InsertOutcome.unsubmittedResponse(InsertRefusal.noFocus) }
        }
        let keys = WindowsPageInsert.returnKeys
        switch await frame.web.devtools(keys.method, params: keys.params[0], within: WindowsPageInsert.deadline) {
        case nil: return InsertOutcome.unconfirmedResponse  // no answer in time: the key may have gone in
        case .some(nil): return InsertOutcome.unsubmittedResponse("the page did not take the key")
        case .some(.some): break
        }
        // the key-down pressed Return; a lost key-up changes nothing the caller acts on
        _ = await frame.web.devtools(keys.method, params: keys.params[1], within: WindowsPageInsert.deadline)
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
