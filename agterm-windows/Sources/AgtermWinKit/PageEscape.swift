import Foundation
import agtermCore

/// PageEscapeKeys is Esc and Ctrl+. on a viewer page (a picture, markdown or text page), upstream #1110's Esc and ⌘.: the
/// page's own layers take a press first (a diff's file list, then a search), and a press they leave closes the viewer.
/// Ctrl+. stands for ⌘., which `text.js` reads as ⌘ and `.`; Windows has no ⌘, and Ctrl+. is free in a page.
public enum PageEscapeKeys {
    /// message is what `script` posts for a press the page left unhandled.
    public static let message = #"{"agtermPageEscape":true}"#
    /// reloadMessage is a browser reload key (F5, Ctrl+R) pressed in a page, which agterm reloads as the strip's Reload does.
    public static let reloadMessage = #"{"agtermPageReload":true}"#
    /// findMessage is Ctrl+F pressed in a page, which agterm's Find takes, as it does over a terminal.
    public static let findMessage = #"{"agtermPageFind":true}"#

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
    /// escapeAction is `escapeHtmlOverlay`'s rule without its close or hide: Windows closes through the session's overlay
    /// teardown, which also destroys the page's frame. Only the page on top of a terminal session acts: a viewer closes, a
    /// `--url` page does what its `--esc` says, any other page keeps Esc for itself, and a page companion is its session.
    public func escapeAction(_ id: UUID) -> PageEscape? {
        guard let slot = htmlOverlaySlot(id), slot.session.content == .terminal,
              let page = slot.session.topmostHtmlOverlay, page.id == id else { return nil }
        return page.escapeAction
    }
}
