import AgtermWinKit
import Foundation
import WinSDK
import agtermCore

/// A page overlay's navigation: one path for the strip's buttons and `session.overlay.navigate` / `.reload`, as macOS's
/// `HtmlOverlayRegistry` is (umputun/agterm fa66d85d), with the rules in agtermCore's `HtmlPageLocation`.
extension NativeShell {
    /// shownPage is session `id`'s page with its frame: a local session's, or a server session's, replica or not.
    func shownPage(_ id: Foundation.UUID) -> (page: HtmlOverlay, frame: PageOverlayFrame)? {
        if let slot = serverPageOverlays[id] { return (slot.page, slot.frame) }
        return local(id)?.pageOverlay.map { ($0.page, $0.frame) }
    }

    /// readPage reads the document session `id`'s page shows; a page that does not answer within the deadline is
    /// given up on, since the control socket waits on the reply.
    func readPage(_ id: Foundation.UUID, visibleText: Bool) async -> OverlayPageRead.Outcome? {
        guard let (page, frame) = shownPage(id) else { return nil }
        guard let web = frame.web else { return .noAnswer }
        guard let json = await web.execute(WindowsPageRead.script(visibleText: visibleText), within: WindowsPageRead.deadline) else {
            log(.warn, "native shell: page read on session \(id) got no answer")
            return .noAnswer
        }
        return WindowsPageRead.outcome(json: json, overlay: page, visibleText: visibleText, address: web.address(of:))
    }

    /// navigatePage runs `navigation` on session `id`'s page; the refusal, nil once done.
    func navigatePage(_ id: Foundation.UUID, _ navigation: HtmlNavigation) -> String? {
        guard let (page, frame) = shownPage(id) else { return OverlayHtmlError.notHtml }
        let history = frame.history
        if let refusal = HtmlPageLocation.navigationRefusal(navigation, overlay: page, canGoBack: history.back,
                                                            canGoForward: history.forward) {
            log(.warn, "native shell: page navigate \(navigation.rawValue) on session \(id) refused: \(refusal)")
            return refusal
        }
        switch navigation {
        case .back, .forward:
            guard frame.go(back: navigation == .back) else { return OverlayHtmlError.noHistory(navigation) }
        case .browser:
            guard let url = HtmlPageLocation.browserURL(page, shown: frame.address()) else { return OverlayHtmlError.unreadablePage }
            let target = Self.nativeTarget(url)
            guard Int(bitPattern: ShellExecuteW(window, Array("open".utf16) + [0], Array(target.utf16) + [0], nil, nil, SW_SHOWNORMAL)) > 32 else {
                return OverlayHtmlError.noBrowser
            }
        case .finder:
            guard let url = HtmlPageLocation.revealURL(page, shown: frame.address()) else { return OverlayHtmlError.finderRequiresFile }
            let arguments = "/select,\"\(Self.nativeTarget(url))\""
            _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("explorer.exe".utf16) + [0], Array(arguments.utf16) + [0], nil, SW_SHOWNORMAL)
        }
        log("native shell: page navigate \(navigation.rawValue) on session \(id)")
        return nil
    }

    /// reloadPage reloads session `id`'s page: the page shown with `current`, else its source, as the Mac's toolbar and
    /// `session.overlay.reload [--current]` do; the refusal, nil once started.
    func reloadPage(_ id: Foundation.UUID, current: Bool) -> String? {
        if let slot = serverPageOverlays[id], slot.page.replicaOf != nil {
            log("native shell: replica page reload on session \(id)")
            return reloadServerPage(id) ? nil : OverlayHtmlError.notRealized
        }
        // a page this machine opened, over a local session or a server's, loads from this machine's files
        let viewer: (page: HtmlOverlay, frame: PageOverlayFrame, text: (any TextPageDriver)?, store: AppStore)
        if let slot = serverPageOverlays[id], let store = server(of: id)?.remote.store {
            viewer = (slot.page, slot.frame, slot.textPage, store)
        } else if let session = local(id), let slot = session.pageOverlay {
            viewer = (slot.page, slot.frame, session.textPage, localStore)
        } else {
            return OverlayHtmlError.notHtml
        }
        if let failure = viewer.store.reloadHtmlOverlay(id, pane: nil, target: current ? .current : .original) { return failure.message }
        if let text = viewer.text {
            text.load()
        } else if current, viewer.frame.address() != nil {
            // a generated document has no address of its own, so it is built again from its file instead
            viewer.frame.reload()
        } else {
            loadPageSource(viewer.frame, viewer.page, store: viewer.store)
        }
        log("native shell: page reload (\(current ? "current" : "original")) on session \(id)")
        placeOverlays()
        return nil
    }

    /// copyPageLink puts the address Open in Browser takes on the clipboard, a file's as its path.
    func copyPageLink(_ id: Foundation.UUID) {
        guard let (page, frame) = shownPage(id), let url = HtmlPageLocation.browserURL(page, shown: frame.address()) else { return }
        NativeTerminal.writeClipboard(Array(Self.nativeTarget(url).utf16) + [0], owner: window)
    }

    /// pageButton runs a strip button but Hide and Close, which the frame wires itself.
    func pageButton(_ id: Foundation.UUID, _ button: PageStrip.Button) {
        switch button {
        case .back: _ = navigatePage(id, .back)
        case .forward: _ = navigatePage(id, .forward)
        case .reload: _ = reloadPage(id, current: true)
        case .browser: _ = navigatePage(id, .browser)
        case .reveal: _ = navigatePage(id, .finder)
        case .copyLink: copyPageLink(id)
        case .review, .more: reviewButton(id, button)
        case .hide, .close, .collapse, .expand: break
        }
    }

    // a file URL as the path Windows tools take, a web address as it is
    private static func nativeTarget(_ url: URL) -> String {
        guard url.isFileURL else { return url.absoluteString }
        return (url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path).replacingOccurrences(of: "/", with: "\\")
    }
}
