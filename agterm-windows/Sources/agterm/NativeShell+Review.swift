import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// A local session's review page: the store places a review in the session's slot and releases it when the review ends or
/// goes elsewhere, and the window draws a page with a bridge for each one placed (`ReviewWebBridge`).
extension NativeShell {
    /// syncReviewPages draws a page for each review the store placed and takes down each one it released.
    func syncReviewPages() {
        for index in locals.indices {
            let id = locals[index].id
            let placed = locals[index].stored.htmlOverlay
            let review = placed?.source.reviewID
            if let bridge = reviewPages[id], bridge.review != review {
                reviewPages.removeValue(forKey: id)
                let frame = locals[index].pageFrame
                locals[index].pageFrame = nil
                if let frame, let window = frame.window { ShowWindow(window, SW_HIDE) }
                // the page lives on, hidden, until it has handed over the last of what was typed
                bridge.close { frame?.destroy() }
            }
            guard let review, let placed, reviewPages[id] == nil, locals[index].pageFrame == nil else { continue }
            let frame = viewerPageFrame(id, page: placed, store: localStore)
            guard let web = frame.web else {
                frame.destroy()
                continue
            }
            let bridge = ReviewWebBridge(review, replica: nil, web: web, assets: reviewAssets, host: .init(
                fail: { [weak self] reason in
                    self?.localStore.failHtmlOverlay(placed.id, error: reason)
                    self?.placeOverlays()
                },
                openLink: { [weak self] url in self?.askToOpen(url) },
                leave: { [weak self] in self?.leaveReviewPage(id, review: review) },
                changed: { [weak self] in
                    self?.placeOverlays()
                    self?.rebuild()
                }))
            bridge.end = { [weak self] exit, done in
                done(NativeApp.reviews.closeReview(review, exit))
                self?.reviewChanged(id, opened: false)
            }
            bridge.wear(pageTheme(id, store: localStore))
            reviewPages[id] = bridge
            locals[index].pageFrame = frame
            bridge.load()
            log("native shell: review page over \(locals[index].name) [\(id)]")
        }
    }

    /// leaveReviewPage takes down session `id`'s page of review `review`, which went elsewhere or whose record is gone.
    private func leaveReviewPage(_ id: Foundation.UUID, review: Foundation.UUID) {
        if localStore.session(withID: id)?.htmlOverlay?.source.reviewID == review, ReviewRegistry.shared.entry(review) == nil {
            localStore.closeOverlay(id)
        }
        reviewChanged(id, opened: false)
    }

    /// askToOpen asks before a link of a reviewed page opens in the browser, as a Mac's Ctrl+click on one does.
    private func askToOpen(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let prompt = AppDialog(title: "Open \(HtmlSource.origin(of: url) ?? url.absoluteString) in your browser?", message: url.absoluteString,
                               buttons: [ControlAskButton(id: "cancel", label: "Cancel"), ControlAskButton(id: "open", label: "Open")],
                               defaultID: "cancel", cancelID: "cancel")
        AppDialogs.present(prompt, owner: window) { answer in
            if answer.buttonID == "open" { NativeTerminal.openInBrowser(url.absoluteString) }
        }
    }

    /// reviewStrip is session `id`'s strip while it shows a review page, laid out to `width` pixels.
    func reviewStrip(_ id: Foundation.UUID, page: HtmlOverlay, width: Int32) -> PageStrip.Content? {
        guard let bridge = reviewPages[id] else { return nil }
        let dpi = window.map { GetDpiForWindow($0) } ?? 96
        return ReviewStrip.content(identity: page.identity, status: bridge.status, diff: bridge.diff, width: width, dpi: dpi) { label in
            (Array(label.utf16) + [0]).withUnsafeBufferPointer { nt_page_strip_text_width(dpi, $0.baseAddress) }
        }
    }

    /// reviewButton runs a press of session `id`'s review strip button; "…" opens the buttons a narrow strip leaves out.
    func reviewButton(_ id: Foundation.UUID, _ button: PageStrip.Button) {
        guard let bridge = reviewPages[id] else { return }
        switch button {
        case .review(let button): press(button, on: bridge)
        case .more:
            guard let page = local(id)?.pageOverlay, let strip = reviewStrip(id, page: page.page, width: page.frame.stripWidth) else { return }
            let left = ReviewStrip.overflow(strip, status: bridge.status, diff: bridge.diff)
            let entries = left.enumerated().map { index, item in
                var entry = NativeMenu.Entry(title: item.label, shortcut: Self.reviewKey(item.button), pick: .reviewButton(index),
                                             enabled: item.enabled, children: [])
                entry.help = item.tip
                return entry
            }
            var point = POINT()
            GetCursorPos(&point)
            guard case .reviewButton(let index)? = showMenu(entries, owner: window, at: point), left.indices.contains(index) else { return }
            press(left[index].button, on: bridge)
        default: break
        }
    }

    private func press(_ button: ReviewStripLayout.Button, on bridge: ReviewWebBridge) {
        switch button {
        case .parts: bridge.showList("parts")
        case .inbox: bridge.showList("questions")
        case .notes: bridge.showList("notes")
        case .hide: bridge.toggleNotes()
        case .fileNote: bridge.writeFileNote()
        case .later: bridge.later()
        case .again: bridge.saveAgain()
        case .cancel: bridge.cancel()
        case .submit: bridge.submit()
        case .changes: bridge.toggleWhole()
        }
    }

    /// reviewKey is the page's own key for a button, which "…" lists beside it.
    private static func reviewKey(_ button: ReviewStripLayout.Button) -> String {
        switch button {
        case .parts: "T"
        case .inbox: "I"
        case .notes: "M"
        case .hide: "S"
        case .fileNote: "Shift+A"
        case .later: "Shift+L"
        case .submit: "Ctrl+Enter"
        case .cancel: "Esc"
        case .changes: "V"
        case .again: ""
        }
    }
}
