import Foundation
import agtermCore

/// WindowsPageRead is the WebView2 half of `session.overlay.page` (upstream #1285): the script ExecuteScript runs in the
/// page's main frame and the decoding of its JSON reply; agtermCore's `OverlayPageRead` decides the rest.
public enum WindowsPageRead {
    /// deadline is how long a page has to answer: the control socket waits on the reply.
    public static let deadline: Duration = .seconds(5)

    /// script reads the main frame's address, title and HTML, or its rendered text, in one evaluation, so the address
    /// names the document read even while a load is pending. WebView2 has no isolated world for ExecuteScript, so the
    /// read takes the prototypes' getters, which a named element (<form name="body">) cannot shadow; the page's own
    /// scripts can still change what it returns, as they can change the page itself.
    public static func script(visibleText: Bool, max: Int = ControlPageDocument.maxBytes) -> String {
        """
        (() => {
            const text = \(visibleText), max = \(max);
            const get = (proto, name, target) => Object.getOwnPropertyDescriptor(proto, name).get.call(target);
            const root = get(Document.prototype, 'documentElement', document);
            const page = get(Document.prototype, 'body', document);
            const body = text ? (page ? get(HTMLElement.prototype, 'innerText', page) : '')
                : (root ? get(Element.prototype, 'outerHTML', root) : '');
            const bytes = new TextEncoder().encode(body).length;
            return {url: get(Document.prototype, 'URL', document), title: get(Document.prototype, 'title', document), bytes,
                body: bytes > max ? null : body};
        })()
        """
    }

    /// outcome decodes ExecuteScript's JSON reply, a failure when the script threw or the page went. The document's own
    /// address, read in the same script so a navigation meanwhile cannot pair it with another page's content, becomes
    /// the address the host records through `address` (a file served from the page's origin names its file).
    public static func outcome(json: String?, overlay: HtmlOverlay, visibleText: Bool,
                               address: (String) -> URL?) -> OverlayPageRead.Outcome {
        let reply = json.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        guard let reply, let url = reply["url"] as? String else { return .failed }
        return OverlayPageRead.outcome(reply: reply, overlay: overlay, shown: address(url), visibleText: visibleText)
    }
}
