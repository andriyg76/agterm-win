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
        // a Ctrl-Tab reaches a page only when it borrows the key: one it left unused goes back to the session switcher,
        // from a field too (upstream #1520)
        if (e.key === 'Tab' && e.ctrlKey && !e.altKey && !e.metaKey) {
          if (!e.repeat) setTimeout(() => {
            if (!e.defaultPrevented) window.chrome && window.chrome.webview && window.chrome.webview.postMessage({agtermCtrlTab: e.shiftKey});
          }, 0);
          return;
        }
        if (e.repeat || e.metaKey || !(e.ctrlKey || e.altKey) || editable(document.activeElement)) return;
        setTimeout(() => {
          if (e.defaultPrevented) return;
          window.chrome && window.chrome.webview && window.chrome.webview.postMessage(
            {agtermPageChord: {key: e.keyCode, ctrl: e.ctrlKey, alt: e.altKey, shift: e.shiftKey}});
        }, 0);
      });
    })();
    """

    /// ctrlTab reads the message `script` posts for a Ctrl-Tab the page left unused: true with Shift held.
    public static func ctrlTab(fromMessage json: String) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any], object.count == 1 else { return nil }
        return object["agtermCtrlTab"] as? Bool
    }

    private struct Message: Decodable {
        struct Press: Decodable { let key: Int32; let ctrl: Bool; let alt: Bool; let shift: Bool }
        let agtermPageChord: Press
    }

    /// chord reads `script`'s message, nil for any other message or a key the keymap has no name for.
    public static func chord(fromMessage json: String) -> Chord? { press(fromMessage: json)?.chord }

    /// press is `chord(fromMessage:)` with the virtual key and modifiers (1 Ctrl, 2 Alt, 4 Shift) the message names,
    /// which the host checks against a press the browser saw before it runs the chord.
    public static func press(fromMessage json: String) -> (chord: Chord, key: Int32, mods: Int32)? {
        guard let press = try? JSONDecoder().decode(Message.self, from: Data(json.utf8)).agtermPageChord,
              let chord = WindowsKeymap.chord(virtualKey: press.key, control: press.ctrl, alt: press.alt, shift: press.shift, win: false)
        else { return nil }
        return (chord, press.key, (press.ctrl ? 1 : 0) | (press.alt ? 2 : 0) | (press.shift ? 4 : 0))
    }
}
