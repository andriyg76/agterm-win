import Foundation

/// HtmlPageLocation is where a page overlay is, as a host that drives its own web view reports it: the page
/// `HtmlPageInfo` names, the address Open in Browser and Copy Link take, the file Show in Finder reveals, and why a
/// navigation is refused. Fork delta: macOS keeps these rules in `HtmlOverlayPage` (`pageURL`, `browserURL`,
/// `navigate`, umputun/agterm fa66d85d); Windows applies them to its WebView2 page.
public enum HtmlPageLocation {
    /// page is what `overlay` shows: `shown`, the web view's address, unless it is nil or one the app made (about:,
    /// data:, a document the host generated and passes as nil), when it is the source itself. A replica's local file is
    /// a copy of the other machine's, so it stands for that source too.
    public static func page(_ overlay: HtmlOverlay, shown: URL?) -> URL? {
        // a pdf page's shown address names its staged load, never the file
        switch overlay.source {
        case .pdf(let path), .replica(let path, .pdf): return URL(fileURLWithPath: path)
        default: break
        }
        if let shown, let scheme = shown.scheme?.lowercased(), scheme != "about", scheme != "data" {
            guard shown.isFileURL, case .replica = overlay.source else { return shown }
        }
        switch overlay.source {
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            return URL(fileURLWithPath: path)
        case .url(let url): return url
        case .files, .unreadable, .review: return nil
        }
    }

    /// pageInfo is what `setHtmlPage` records for `overlay` showing `shown`: a file page by its path, a web page by
    /// its address, and an empty title as none.
    public static func pageInfo(_ overlay: HtmlOverlay, shown: URL?, title: String?, canGoBack: Bool,
                                canGoForward: Bool) -> HtmlPageInfo? {
        guard let url = page(overlay, shown: shown) else { return nil }
        return HtmlPageInfo(page: url.isFileURL ? url.path(percentEncoded: false) : url.absoluteString,
                            title: title.flatMap { $0.isEmpty ? nil : $0 }, canGoBack: canGoBack, canGoForward: canGoForward)
    }

    /// browserURL is the address Open in Browser and Copy Link take: a file kind's own file, and for a web page the
    /// page shown while it is on the web, else the address it opened with.
    public static func browserURL(_ overlay: HtmlOverlay, shown: URL?) -> URL? {
        switch overlay.source {
        case .files, .unreadable, .review: return nil
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path):
            return URL(fileURLWithPath: path)
        case .url(let original):
            guard let shown, shown.scheme == "http" || shown.scheme == "https" else { return original }
            return shown
        }
    }

    /// revealURL is the file Show in Finder selects: the file page shown, nil for a page that is not a file here.
    public static func revealURL(_ overlay: HtmlOverlay, shown: URL?) -> URL? {
        guard case .file = overlay.source, let url = page(overlay, shown: shown), url.isFileURL else { return nil }
        return url
    }

    /// navigationRefusal is why `navigation` cannot run on `overlay` with that history, nil when it can.
    public static func navigationRefusal(_ navigation: HtmlNavigation, overlay: HtmlOverlay, canGoBack: Bool,
                                         canGoForward: Bool) -> String? {
        switch navigation {
        case .back: return canGoBack ? nil : OverlayHtmlError.noHistory(.back)
        case .forward: return canGoForward ? nil : OverlayHtmlError.noHistory(.forward)
        case .browser:
            switch overlay.source {
            case .replica: return OverlayHtmlError.remoteFile
            case .markdown: return OverlayHtmlError.markdownInOverlay
            case .text: return OverlayHtmlError.textInOverlay
            case .document: return OverlayHtmlError.documentInOverlay
            case .pdf: return OverlayHtmlError.pdfInOverlay
            case .files, .unreadable, .review: return OverlayHtmlError.unreadablePage
            case .file, .url, .image: return nil
            }
        case .finder:
            if case .replica = overlay.source { return OverlayHtmlError.remoteFile }
            guard case .file = overlay.source else { return OverlayHtmlError.finderRequiresFile }
            return nil
        }
    }
}
