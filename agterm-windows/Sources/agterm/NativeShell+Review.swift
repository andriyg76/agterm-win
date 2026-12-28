import AgtermWinKit
import Foundation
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
                changed: { [weak self] in self?.rebuild() }))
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
}
