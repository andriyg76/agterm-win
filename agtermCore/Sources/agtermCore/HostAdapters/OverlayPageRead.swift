import Foundation

/// OverlayPageRead is `session.overlay.page`'s host-free part (upstream #1285): which page a host reads, how the read
/// script's reply becomes the document, and the reply each outcome gives. A host runs the script in its web view;
/// macOS keeps its own copy in `HtmlPageWebView+Document` and `ControlServer+PageRead`. A fork delta.
public enum OverlayPageRead {
    public enum Outcome: Equatable, Sendable {
        case read(ControlPageDocument)
        case tooLarge(Int)
        case noAnswer
        case failed
    }

    /// refusal is what refuses a read before the page is asked: only a loaded file or web page is read.
    public static func refusal(_ overlay: HtmlOverlay) -> String? {
        guard [.file, .url].contains(overlay.source.kind) else { return OverlayHtmlError.pageKind }
        switch overlay.loadState {
        case .loaded: return nil
        case .loading: return OverlayHtmlError.pageNotLoaded
        case .failed: return OverlayHtmlError.pageFailed(overlay.loadError)
        }
    }

    /// outcome turns the script's reply, `{title, bytes, body}` with a null body over the limit, into the document. Its
    /// address is the page as `tree` reports it, from `shown`, the address the host records for the page (a file page
    /// served from a virtual host names its file, not the host's address). A nil or malformed reply is a script that
    /// threw or a page that went.
    public static func outcome(reply: [String: Any]?, overlay: HtmlOverlay, shown: URL?, visibleText: Bool) -> Outcome {
        guard let reply, let bytes = (reply["bytes"] as? NSNumber)?.intValue,
              let page = HtmlPageLocation.pageInfo(overlay, shown: shown, title: nil, canGoBack: false,
                                                   canGoForward: false)?.page else { return .failed }
        guard let body = reply["body"] as? String else { return .tooLarge(bytes) }
        let title = (reply["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .read(ControlPageDocument(page: page, title: title, html: visibleText ? nil : body, text: visibleText ? body : nil))
    }

    /// response is the control reply for session `id`'s read.
    public static func response(_ outcome: Outcome, session id: UUID, visibleText: Bool) -> ControlResponse {
        switch outcome {
        case .read(let document):
            var result = ControlResult(id: id.uuidString)
            result.document = document
            return ControlResponse(ok: true, result: result)
        case .tooLarge(let bytes): return ControlResponse(ok: false, error: OverlayHtmlError.pageTooLarge(bytes, text: visibleText))
        case .noAnswer: return ControlResponse(ok: false, error: OverlayHtmlError.pageNoAnswer)
        case .failed: return ControlResponse(ok: false, error: OverlayHtmlError.pageUnreadable)
        }
    }
}
