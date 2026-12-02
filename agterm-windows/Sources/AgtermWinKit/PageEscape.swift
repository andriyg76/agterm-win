import Foundation
import agtermCore

/// PageEscape is Esc and Ctrl+. on a viewer page (a picture, markdown or text page), upstream #1110's Esc and ⌘.: the
/// page's own layers take a press first (a diff's file list, then a search), and a press they leave closes the viewer.
/// Ctrl+. stands for ⌘., which `text.js` reads as ⌘ and `.`; Windows has no ⌘, and Ctrl+. is free in a page.
public enum PageEscape {
    /// message is what `script` posts for a press the page left unhandled.
    public static let message = #"{"agtermPageEscape":true}"#

    /// script runs after a viewer's own scripts, so its bubbling listener sees what theirs did: it drops a held key's
    /// repeats, as a Mac's viewer drops them before WebKit, so holding Esc cannot clear a search and close the page at
    /// once; it hands Ctrl+. to the page as `text.js`'s ⌘.; and it posts `message` for a bare Esc or a Ctrl+. no layer took.
    public static let script = """
    (() => {
      const post = () => window.chrome && window.chrome.webview && window.chrome.webview.postMessage({agtermPageEscape: true});
      const bareEscape = (e) => e.key === 'Escape' && !e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey;
      const ctrlPeriod = (e) => e.key === '.' && e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey;
      window.addEventListener('keydown', (e) => {
        if (e.agtermPeriod || !(e.key === 'Escape' || ctrlPeriod(e))) return;
        if (e.repeat) { e.preventDefault(); e.stopImmediatePropagation(); return; }
        if (!ctrlPeriod(e)) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        const period = new KeyboardEvent('keydown', {key: '.', code: 'Period', metaKey: true, bubbles: true, cancelable: true});
        period.agtermPeriod = true;
        if ((e.target || document).dispatchEvent(period)) post();
      }, true);
      window.addEventListener('keydown', (e) => {
        if (bareEscape(e) && !e.repeat && !e.defaultPrevented) post();
      });
    })();
    """
}

extension AppStore {
    /// escapeClosesViewer is `closeViewerOnEscape`'s rule without its close: Windows closes through the session's
    /// overlay teardown, which also destroys the page's frame. Only a viewer on top of a terminal session closes; a web
    /// page keeps Esc for its own forms, and a page companion is its session.
    public func escapeClosesViewer(_ id: UUID) -> Bool {
        guard let slot = htmlOverlaySlot(id), slot.session.content == .terminal,
              let page = slot.session.topmostHtmlOverlay, page.id == id else { return false }
        return page.source.kind.isViewer
    }
}
