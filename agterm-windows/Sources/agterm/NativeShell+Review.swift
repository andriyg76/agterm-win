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
            reviewPages[id] = keptReview(review, page: placed, over: id, web: web, store: localStore)
            locals[index].pageFrame = frame
            log("native shell: review page over \(locals[index].name) [\(id)]")
        }
        syncServerReviewPages()
    }

    /// syncServerReviewPages does the same for a review this PC keeps over a server session, whose page takes the slot of
    /// the pages its server presents. It stays while the server is out of reach: the review is this PC's.
    private func syncServerReviewPages() {
        let store = reviewStore
        for (id, bridge) in reviewPages where local(id) == nil {
            let placed = store.session(withID: id)?.htmlOverlay
            guard placed?.replicaOf != nil || placed?.source.reviewID != bridge.review else { continue }
            reviewPages.removeValue(forKey: id)
            guard let slot = serverPageOverlays[id], slot.review == nil, slot.page.replicaOf == nil else {
                bridge.close()
                continue
            }
            serverPageOverlays.removeValue(forKey: id)
            if let window = slot.frame.window { ShowWindow(window, SW_HIDE) }
            bridge.close { slot.frame.destroy() }
        }
        guard serverName != nil else { return }
        for session in store.workspaces.flatMap(\.sessions) {
            let id = session.id
            guard let placed = session.htmlOverlay, placed.replicaOf == nil, let review = placed.source.reviewID, reviewPages[id] == nil,
                  serverPageOverlays[id] == nil, serverOverlays[id] == nil else { continue }
            let frame = viewerPageFrame(id, page: placed, store: store)
            guard let web = frame.web else {
                frame.destroy()
                continue
            }
            serverPageOverlays[id] = ServerPageOverlay(page: placed, sizePercent: session.overlaySizePercent, hidden: false, frame: frame,
                                                       channel: nil, offer: nil)
            reviewPages[id] = keptReview(review, page: placed, over: id, web: web, store: store)
            log("native shell: review page kept here over server session [\(id)]")
        }
    }

    /// keptReview is the bridge of review `review`, which this PC keeps, on session `id`'s page `placed` in `store`.
    private func keptReview(_ review: Foundation.UUID, page placed: HtmlOverlay, over id: Foundation.UUID, web: WebOverlayPage,
                            store: AppStore) -> ReviewWebBridge {
        let bridge = ReviewWebBridge(review, replica: nil, web: web, assets: reviewAssets, host: .init(
            fail: { [weak self, weak store] reason in
                store?.failHtmlOverlay(placed.id, error: reason)
                self?.placeOverlays()
            },
            openLink: { [weak self] url in self?.askToOpen(url) },
            leave: { [weak self, weak store] in
                guard let store else { return }
                self?.leaveReviewPage(id, review: review, store: store)
            },
            changed: { [weak self] in
                self?.placeOverlays()
                self?.rebuild()
            }))
        bridge.end = { [weak self] exit, done in
            done(NativeApp.reviews.closeReview(review, exit))
            self?.reviewChanged(id, opened: false)
        }
        bridge.wear(pageTheme(id, store: store))
        bridge.load()
        return bridge
    }

    /// leaveReviewPage takes down session `id`'s page of review `review`, which went elsewhere or whose record is gone.
    private func leaveReviewPage(_ id: Foundation.UUID, review: Foundation.UUID, store: AppStore) {
        if store.session(withID: id)?.htmlOverlay?.source.reviewID == review, ReviewRegistry.shared.entry(review) == nil {
            store.closeOverlay(id)
        }
        reviewChanged(id, opened: false)
    }

    /// askToOpen asks before a link of a reviewed page opens in the browser, as a Mac's Ctrl+click on one does.
    func askToOpen(_ url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        let prompt = AppDialog(title: L10n.t("dialog.openInBrowser", ["origin": HtmlSource.origin(of: url) ?? url.absoluteString]), message: url.absoluteString,
                               buttons: [ControlAskButton(id: "cancel", label: L10n.t("common.cancel")), ControlAskButton(id: "open", label: L10n.t("dialog.open"))],
                               defaultID: "cancel", cancelID: "cancel")
        AppDialogs.present(prompt, owner: window) { answer in
            if answer.buttonID == "open" { NativeTerminal.openInBrowser(url.absoluteString) }
        }
    }

    /// showServerReview draws review `review`, which `server` keeps, on server session `sessionID`'s page `frame`: a
    /// replica over the page's channel takes every edit there. Why it could not, else nil.
    func showServerReview(_ review: Foundation.UUID, on server: Server, sessionID: Foundation.UUID, token: String,
                          frame: PageOverlayFrame) -> String? {
        guard let web = frame.web else { return "page not shown" }
        let transport: PageServeProcessTransport
        do {
            transport = try PageServeProcessTransport.start(host: server.remote.host, token: token)
        } catch {
            return "the origin cannot be reached for this page"
        }
        let channel = PageServeClient()
        let replica = ReviewReplica(channel)
        let store = server.remote.store
        let bridge = ReviewWebBridge(review, replica: replica, web: web, assets: reviewAssets, host: .init(
            fail: { [weak self] reason in
                guard let page = self?.serverPageOverlays[sessionID]?.page.id else { return }
                store.failHtmlOverlay(page, error: reason)
                self?.placeOverlays()
            },
            openLink: { [weak self] url in self?.askToOpen(url) },
            // the review went elsewhere or ended there: the server takes its page down, and this copy goes with it
            leave: { [weak self] in
                guard let origin = self?.serverPageOverlays[sessionID]?.page.replicaOf else { return }
                store.closeReplicaPage(origin.uuidString, forSession: sessionID)
            },
            changed: { [weak self] in
                self?.placeOverlays()
                self?.rebuild()
            }))
        bridge.wear(pageTheme(sessionID, store: store))
        serverPageOverlays[sessionID]?.review = ServerReview(bridge: bridge, replica: replica, channel: channel)
        NativeApp.reviewHosts[review] = server.name
        channel.onClose = { [weak self] in
            // a lost connection leaves the review open on the server, which shows it again on the next screen
            guard let origin = self?.serverPageOverlays[sessionID]?.page.replicaOf else { return }
            store.closeReplicaPage(origin.uuidString, forSession: sessionID)
        }
        channel.start(transport)
        bridge.load()
        log("native shell: review page over server session [\(sessionID)] of \(server.name)")
        return nil
    }

    /// release takes down a server page that left its slot: a review's copy first hands over what was typed.
    func release(_ slot: ServerPageOverlay) {
        slot.textPage?.stop()
        slot.channel?.close()
        guard let review = slot.review else { return slot.frame.destroy() }
        if let window = slot.frame.window { ShowWindow(window, SW_HIDE) }
        review.channel.onClose = nil
        // the replica's last edits are the page's handover, so its channel closes only after both
        review.bridge.close { [frame = slot.frame] in
            frame.destroy()
            Task { @MainActor in
                await review.replica.finish()
                review.channel.close("page closed")
            }
        }
    }

    /// reviewBridge is the bridge of the review session `id` shows, kept here or by its server.
    func reviewBridge(_ id: Foundation.UUID) -> ReviewWebBridge? { reviewPages[id] ?? serverPageOverlays[id]?.review?.bridge }

    /// reviewStrip is session `id`'s strip while it shows a review page, laid out to `width` pixels.
    func reviewStrip(_ id: Foundation.UUID, page: HtmlOverlay, width: Int32) -> PageStrip.Content? {
        guard let bridge = reviewBridge(id) else { return nil }
        let dpi = window.map { GetDpiForWindow($0) } ?? 96
        return ReviewStrip.content(identity: page.identity, status: bridge.status, diff: bridge.diff, width: width, dpi: dpi) { label in
            (Array(label.utf16) + [0]).withUnsafeBufferPointer { nt_page_strip_text_width(dpi, $0.baseAddress) }
        }
    }

    /// reviewButton runs a press of session `id`'s review strip button; "…" opens the buttons a narrow strip leaves out.
    func reviewButton(_ id: Foundation.UUID, _ button: PageStrip.Button) {
        guard let bridge = reviewBridge(id) else { return }
        switch button {
        case .review(let button): press(button, on: bridge)
        case .more:
            let shown = local(id)?.pageOverlay.map { ($0.page, $0.frame) } ?? serverPageOverlays[id].map { ($0.page, $0.frame) }
            guard let (page, frame) = shown, let strip = reviewStrip(id, page: page, width: frame.stripWidth) else { return }
            let left = ReviewStrip.overflow(strip, status: bridge.status, diff: bridge.diff)
            let entries = NativeMenu.reviewButtons(left.map { ($0.label, Self.reviewKey($0.button), $0.enabled, $0.tip) })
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
