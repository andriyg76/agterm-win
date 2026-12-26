import Foundation
import agtermCore

/// WindowsPageInsert is `insert` into a page's focused field, as upstream's `HtmlPageWebView+Insert` does it: a
/// preflight that checks the field can take the text whole and keeps it, typing through DevTools `Input.insertText`
/// (trusted input events, as a Mac web view's `insertText`), and a check that the field took exactly that.
/// WebView2 has no isolated script world, so the kept field state sits under a per-insert, non-enumerable key of the
/// page's own world, and no IME composition is tracked (a Mac page's `compositionstart` listener needs a start script).
public enum WindowsPageInsert {
    /// Check is the preflight's answer about the focused field.
    public enum Check: String, Sendable {
        case ready, frame, noField, readOnly, oneLine, tooLong
    }

    public static let deadline: Duration = .seconds(5)

    private static func literal(_ value: String) -> String {
        (try? String(decoding: JSONEncoder().encode(value), as: UTF8.self)) ?? "\"\""
    }

    // through Document.prototype: a named element (<img name="activeElement">) shadows document's own properties
    private static let focused = """
        const active = (proto, root) => Object.getOwnPropertyDescriptor(proto, 'activeElement').get.call(root);
        let node = active(Document.prototype, document);
        while (node && node.shadowRoot && active(ShadowRoot.prototype, node.shadowRoot)) {
            node = active(ShadowRoot.prototype, node.shadowRoot);
        }
        const drop = state => {
            clearTimeout(state.timer);
            if (state.listener) state.node.removeEventListener('input', state.listener);
            if (state.guard) removeEventListener('beforeinput', state.guard, true);
            if (state.keyGuard) removeEventListener('keydown', state.keyGuard, true);
            delete globalThis[key];
        };
        """

    /// preflight checks the main frame's focused field can take `text` and keeps it for `verify` under `token`.
    public static func preflight(text: String, token: String) -> String {
        """
        (() => {
        const text = \(literal(text)), key = \(literal("agtermInsert-" + token));
        \(focused)
        if (node instanceof HTMLIFrameElement || node instanceof HTMLFrameElement) return 'frame';
        const area = node instanceof HTMLTextAreaElement;
        if (!area && !(node instanceof HTMLInputElement)) return 'noField';
        if (node.readOnly || node.disabled) return 'readOnly';
        const start = node.selectionStart, end = node.selectionEnd;
        if (typeof start !== 'number' || typeof end !== 'number') return 'noField';
        if (!area && /[\\r\\n]/.test(text)) return 'oneLine';
        const value = node.value;
        if (node.maxLength >= 0 && value.length - (end - start) + text.length > node.maxLength) return 'tooLong';
        const state = {node, expected: value.slice(0, start) + text + value.slice(end), typed: false};
        state.listener = e => { if (e.isTrusted) state.typed = true; };
        node.addEventListener('input', state.listener);
        // the typing lands wherever the keyboard is when it arrives, so text meant for this field that reaches another
        // one, or arrives once the page has lost the keyboard, is cancelled before it changes anything
        state.guard = e => {
            if (!e.isTrusted || e.data !== text) return;
            removeEventListener('beforeinput', state.guard, true);
            if (e.composedPath()[0] !== node || !document.hasFocus()) { e.preventDefault(); e.stopImmediatePropagation(); state.blocked = true; }
        };
        addEventListener('beforeinput', state.guard, true);
        state.timer = setTimeout(() => drop(state), 15000);
        Object.defineProperty(globalThis, key, {value: state, configurable: true, enumerable: false});
        return 'ready';
        })()
        """
    }

    /// recheck answers `ready` while the field kept under `token` still has the keyboard, run right before the typing;
    /// otherwise it drops what the preflight kept and answers `moved`.
    public static func recheck(token: String) -> String {
        """
        (() => {
        const key = \(literal("agtermInsert-" + token));
        \(focused)
        const state = globalThis[key];
        if (!state) return 'moved';
        if (node === state.node) return 'ready';
        drop(state);
        return 'moved';
        })()
        """
    }

    /// armed answers `armed` while the Return guard `verify(token:guardReturn:)` left under `token` is still in the page,
    /// run right before the Return; `lost` once a reload or navigation took it, so an unguarded Return never goes in.
    public static func armed(token: String) -> String {
        """
        (() => {
        const key = \(literal("agtermInsert-" + token));
        return globalThis[key] ? 'armed' : 'lost';
        })()
        """
    }

    /// release drops what the preflight kept under `token`, its guard included, for an insert refused after it.
    public static func release(token: String) -> String {
        """
        (() => {
        const key = \(literal("agtermInsert-" + token));
        \(focused)
        const state = globalThis[key];
        if (state) drop(state);
        return 'released';
        })()
        """
    }

    /// verify answers `confirmed` when the field kept under `token` still has the keyboard and holds what was expected.
    /// With `guardReturn` a confirmed field stays kept for `returned`: the Return pressed next lands wherever the keyboard
    /// is when it arrives, so one that reaches another field, or arrives once the page has lost the keyboard, is cancelled
    /// before the page acts on it (the page's own scripts can move focus while the host checks the window again). The
    /// guard holds every Enter until `returned` drops it, and the last one decides the outcome, so an Enter the user
    /// types in that moment neither disarms it nor answers for the injected one that follows.
    public static func verify(token: String, guardReturn: Bool = false) -> String {
        """
        (() => {
        const key = \(literal("agtermInsert-" + token));
        \(focused)
        const state = globalThis[key];
        if (!state) return 'lost';
        drop(state);
        if (state.blocked) return 'blocked';
        if (!(node === state.node && state.typed && state.node.value === state.expected)) return 'changed';
        if (\(guardReturn)) {
            const kept = {node: state.node};
            kept.keyGuard = e => {
                if (!e.isTrusted || e.key !== 'Enter') return;
                if (e.composedPath()[0] !== kept.node || !document.hasFocus()) {
                    e.preventDefault(); e.stopImmediatePropagation(); kept.outcome = 'blocked';
                    try { sessionStorage.removeItem(key); } catch (_) {}
                } else {
                    kept.outcome = 'pressed';
                    // a form's submit replaces the document, and this with it; the tab's session storage stays
                    try { sessionStorage.setItem(key, 'pressed'); } catch (_) {}
                }
            };
            addEventListener('keydown', kept.keyGuard, true);
            kept.timer = setTimeout(() => drop(kept), 15000);
            Object.defineProperty(globalThis, key, {value: kept, configurable: true, enumerable: false});
        }
        return 'confirmed';
        })()
        """
    }

    /// returned answers what became of the Return pressed after `verify(token:guardReturn:)`: `pressed` when it reached
    /// the field that took the text, also when the page then navigated on it (the mark the guard left in the tab's session
    /// storage tells), `blocked` when the guard cancelled it elsewhere, `unseen` when no Return reached the page, `lost`
    /// when the guard is gone without that mark (a navigation that came before the key, or one across origins); it drops
    /// what was kept and the mark either way.
    public static func returned(token: String) -> String {
        """
        (() => {
        const key = \(literal("agtermInsert-" + token));
        \(focused)
        const state = globalThis[key];
        let mark = null;
        try { mark = sessionStorage.getItem(key); sessionStorage.removeItem(key); } catch (_) {}
        if (!state) return mark === 'pressed' ? 'pressed' : 'lost';
        drop(state);
        return state.outcome || 'unseen';
        })()
        """
    }

    /// typing is the DevTools method and parameters that type `text` into the focused field.
    public static func typing(_ text: String) -> (method: String, params: String) {
        ("Input.insertText", "{\"text\":\(literal(text))}")
    }

    /// returnKeys is the DevTools method and the key-down and key-up parameters that press Return in the focused field,
    /// as the Return key does: a chat box sends, a form submits, a multi-line field gets a line break.
    public static let returnKeys: (method: String, params: [String]) = ("Input.dispatchKeyEvent", ["keyDown", "keyUp"].map {
        "{\"type\":\"\($0)\",\"key\":\"Enter\",\"code\":\"Enter\",\"windowsVirtualKeyCode\":13,\"nativeVirtualKeyCode\":13"
            + ($0 == "keyDown" ? ",\"text\":\"\\r\",\"unmodifiedText\":\"\\r\"}" : "}")
    })

    /// answer reads a script's JSON string result.
    public static func answer(_ json: String?) -> String? {
        json.flatMap { try? JSONDecoder().decode(String.self, from: Data($0.utf8)) }
    }

    /// refusal is the error a preflight answer other than ready gives; nil for ready.
    public static func refusal(_ check: Check) -> String? {
        switch check {
        case .ready: nil
        case .frame: InsertRefusal.inFrame
        case .noField: InsertRefusal.noField
        case .readOnly: InsertRefusal.readOnly
        case .oneLine: InsertRefusal.oneLine
        case .tooLong: InsertRefusal.tooLong
        }
    }
}
