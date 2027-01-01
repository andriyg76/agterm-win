import Foundation
import agtermCore

/// WindowsHtmlBridgeScripts is the page side of the page bridge (`agterm.request` and the `data-agterm` adapter of the
/// Mac's `HtmlOverlayBridge`) over WebView2, whose `postMessage` has no reply: each request is numbered and settled by
/// `replyScript`, run through `ExecuteScript`. macOS and agterm-linux keep their own copies, whose handlers reply and
/// whose adapter runs in a world of its own; WebView2 has neither, so here the adapter shares the page's world.
public enum WindowsHtmlBridgeScripts {
    /// Members is what a `--js` page's `window.agterm` offers beside `request` (upstream #1483, #1493): nothing, the
    /// stand-ins a page another host serves gets (`expose` that registers nothing, `emit` through the page's origin), or
    /// `expose` and `emit` of a local file page, whose calls and events this host answers itself.
    public enum Members: Sendable {
        case none, replica, calls
    }

    /// pageScript installs the bridge at document start: the adapter always, `agterm.request` and `members` only for a
    /// `--js` page.
    public static func pageScript(javascript: Bool, members: Members = .none) -> String {
        """
        (() => {
          if (window.\(replyFunction)) return;
          const pending = new Map();
          let next = 0;
          const post = (key, body) => new Promise((resolve, reject) => {
            next += 1;
            pending.set(next, {resolve, reject});
            window.chrome.webview.postMessage({[key]: next, ...body});
          });
          const handler = {postMessage: (request) => post('\(messageKey)', {request})};
          Object.defineProperty(window, '\(replyFunction)', {value: (id, error, result) => {
            const waiter = pending.get(id);
            if (!waiter) return;
            pending.delete(id);
            if (error === null) waiter.resolve(result); else waiter.reject(new Error(error));
          }});
          \(javascript ? helper(members) : "")
          \(adapter)
        })();
        """
    }

    /// request reads a message the page script posted: its number and the request as the page wrote it, which the
    /// caller hands to `HtmlBridge.request` or to the page's origin. Nil for any other message.
    public static func request(fromMessage json: String) -> (id: Int, request: Data)? {
        guard let message = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let id = message[messageKey] as? Int, let request = message["request"],
              JSONSerialization.isValidJSONObject(request),
              let data = try? JSONSerialization.data(withJSONObject: request) else { return nil }
        return (id, data)
    }

    /// replyScript settles request `id` from a reply envelope as JSON text, read untyped so a result field this
    /// build does not know still reaches the page.
    public static func replyScript(id: Int, raw: String) -> String {
        guard let envelope = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            return failureScript(id: id, error: "invalid reply")
        }
        guard envelope["ok"] as? Bool == true else {
            return failureScript(id: id, error: envelope["error"] as? String ?? "request failed")
        }
        let result = envelope["result"].flatMap { JSONSerialization.isValidJSONObject($0) ? $0 : nil } ?? [String: Any]()
        guard let data = try? JSONSerialization.data(withJSONObject: result) else {
            return failureScript(id: id, error: "reply could not be encoded")
        }
        return "window.\(replyFunction)(\(id), null, \(String(decoding: data, as: UTF8.self)));"
    }

    /// replyScript settles request `id` from a response this host dispatched itself.
    public static func replyScript(id: Int, response: ControlResponse) -> String {
        guard let data = try? JSONEncoder().encode(response) else {
            return failureScript(id: id, error: "reply could not be encoded")
        }
        return replyScript(id: id, raw: String(decoding: data, as: UTF8.self))
    }

    /// failureScript rejects request `id` with `error`.
    public static func failureScript(id: Int, error: String) -> String {
        let quoted = (try? JSONSerialization.data(withJSONObject: error, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) }
        return "window.\(replyFunction)(\(id), \(quoted ?? "\"request failed\""), null);"
    }

    /// servesLocalFile says whether the document at `source` is still the local file page opened from `file`: that file,
    /// or one inside `grant` when the page has one. A page that navigated anywhere else gets no bridge.
    public static func servesLocalFile(source: String, file: String, grant: String?) -> Bool {
        guard let url = URL(string: source), url.scheme?.lowercased() == "file" else { return false }
        let shown = windowsPath(url.path)
        if let grant { return shown.hasPrefix(windowsPath(grant).trimmingSuffix("\\") + "\\") }
        return shown == windowsPath(file)
    }

    // a file URL's path is /C:/dir/name; compared as C:\dir\name, case-insensitive like NTFS
    private static func windowsPath(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "/", with: "\\")
        if path.hasPrefix("\\"), path.dropFirst().prefix(2).last == ":" { path.removeFirst() }
        return path.lowercased()
    }

    static let messageKey = "agtermBridge"
    static let replyFunction = "__agtermBridgeReply"

    // the page's own entry point; the second argument is the request envelope, not the arguments themselves
    private static func helper(_ members: Members) -> String {
        let extra = switch members {
        case .none: "{}"
        case .replica: "{expose: async () => async () => {}, emit: \(PageCallScripts.emit("request('page.emit', {args: body})"))}"
        case .calls: PageCallScripts.members
        }
        return """
            const request = (cmd, {target, args} = {}) => {
                const body = {cmd};
                if (target !== undefined) body.target = target;
                if (args !== undefined) body.args = args;
                return handler.postMessage(body);
              };
              Object.defineProperty(window, 'agterm', {value: Object.freeze({request, ...\(extra)}), enumerable: false});
            """
    }

    // the Mac's adapter text, with `handler` from the transport above in scope
    private static let adapter = """
        const show = (el, text) => {
            const selector = el.getAttribute('data-agterm-into');
            const into = selector ? document.querySelector(selector) : null;
            if (into) into.textContent = text;
          };
          const shown = (result) => {
            if (result && typeof result.text === 'string') return result.text;
            return JSON.stringify(result ?? {});
          };
          const formArgs = (form, args, submitter) => {
            const seen = new Set();
            for (const control of form.elements) {
              const name = control.name;
              if (!name || control.matches(':disabled')) continue;
              const type = (control.type || '').toLowerCase();
              if (['submit', 'button', 'reset', 'image'].includes(type) && control !== submitter) continue;
              if (type === 'file') throw new Error(`file inputs are not supported: ${name}`);
              if (type === 'radio' && !control.checked) continue;
              let value;
              if (type === 'checkbox') {
                value = control.checked;
              } else if (type === 'number') {
                if (control.value === '') continue;
                value = control.valueAsNumber;
                if (!Number.isFinite(value)) throw new Error(`not a number: ${name}`);
              } else if (control instanceof HTMLSelectElement && control.multiple) {
                const picked = Array.from(control.selectedOptions);
                if (picked.length > 1) throw new Error(`more than one value for ${name}`);
                if (picked.length === 0) continue;
                value = picked[0].value;
              } else {
                value = control.value;
              }
              if (seen.has(name)) throw new Error(`more than one value for ${name}`);
              seen.add(name);
              args[name] = value;
            }
            return args;
          };
          const send = (el, form, submitter) => {
            const body = {cmd: el.getAttribute('data-agterm')};
            const target = el.getAttribute('data-agterm-target');
            if (target !== null) body.target = target;
            try {
              const base = el.getAttribute('data-agterm-args');
              let args = base === null ? undefined : JSON.parse(base);
              if (form) args = formArgs(form, args ?? {}, submitter);
              if (args !== undefined) body.args = args;
            } catch (error) {
              show(el, error.message);
              return;
            }
            handler.postMessage(body).then((result) => show(el, shown(result)), (error) => show(el, error.message));
          };
          document.addEventListener('submit', (event) => {
            const form = event.target;
            if (!(form instanceof HTMLFormElement) || !form.hasAttribute('data-agterm')) return;
            event.preventDefault();
            send(form, form, event.submitter);
          }, true);
          document.addEventListener('click', (event) => {
            const el = event.target instanceof Element ? event.target.closest('[data-agterm]') : null;
            if (!el || el instanceof HTMLFormElement || el.closest('form[data-agterm]')) return;
            if (el instanceof HTMLButtonElement && el.type !== 'button') return;
            event.preventDefault();
            send(el, null, null);
          }, true);
        """
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
