import Foundation
import agtermCore

/// PageShortcutKeys hands agterm a chord pressed in a page that the page left alone, so Reopen Closed Item works with a
/// page in front, as a Mac's menu chord does over a web view (upstream ce6ef84e8). A press in a field, an editable
/// element or a frame stays the page's, which keeps its own undo and redo there; so does one the page's own handler
/// took (`defaultPrevented`, read once the press has gone through every handler, its own included), and a held key's
/// repeats. Only a Ctrl or Alt chord goes out. A page with JavaScript off runs no listener and sends nothing: it cannot
/// tell whether one of its fields has the keyboard, so the chord stays the page's there.
public enum PageShortcutKeys {
    /// script rides the theme script, which every document runs at creation and again once its DOM is parsed, so it
    /// installs its listener once; a listener added at creation runs before the page's own, so it decides a turn later.
    public static let script = """
    (() => {
      if (window.__agtermPageShortcutKeys) return;
      window.__agtermPageShortcutKeys = true;
      const editable = (el) => {
        while (el && el.shadowRoot && el.shadowRoot.activeElement) el = el.shadowRoot.activeElement;
        return !!el && (el.isContentEditable || ['INPUT', 'TEXTAREA', 'SELECT', 'IFRAME'].includes(el.tagName));
      };
      window.addEventListener('keydown', (e) => {
        if (e.repeat || e.metaKey || !(e.ctrlKey || e.altKey) || editable(document.activeElement)) return;
        setTimeout(() => {
          if (e.defaultPrevented) return;
          window.chrome && window.chrome.webview && window.chrome.webview.postMessage(
            {agtermPageChord: {key: e.keyCode, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey}});
        }, 0);
      });
    })();
    """

    private struct Message: Decodable {
        struct Press: Decodable { let key: Int32; let ctrl: Bool; let alt: Bool; let shift: Bool }
        let agtermPageChord: Press
    }

    /// chord reads `script`'s message, nil for any other message or a key the keymap has no name for.
    public static func chord(fromMessage json: String) -> Chord? {
        guard let press = try? JSONDecoder().decode(Message.self, from: Data(json.utf8)).agtermPageChord else { return nil }
        return WindowsKeymap.chord(virtualKey: press.key, control: press.ctrl, alt: press.alt, shift: press.shift, win: false)
    }
}
