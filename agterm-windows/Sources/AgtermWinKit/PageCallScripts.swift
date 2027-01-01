import Foundation
import agtermCore

/// PageCallScripts is the page side of page calls and events over WebView2 (upstream #1483 `agterm.expose` with
/// `agtermctl call`, #1493 `agterm.emit`), the Mac's `HtmlPageCalls.members`. WebView2's `postMessage` has no reply and
/// `ExecuteScript` does not wait for a promise, so each registration or event is numbered and settled through the bridge's
/// reply function, and a call's answer comes back as a message of its own. Every message names the document it came from,
/// so the host forgets what a replaced document registered once the next one speaks, which it does at its start.
public enum PageCallScripts {
    static let messageKey = "agtermCalls"
    static let answerKey = "agtermAnswer"
    static let invokeFunction = "__agtermInvoke"
    /// maxCalls bounds the calls waiting on one page; maxValueBytes a handler's answer as JSON text, as on a Mac.
    public static let maxCalls = 64
    public static let maxValueBytes = 1 << 20

    /// emit is `agterm.emit` as a script expression; `send` is the expression that delivers `body` and waits for it. The
    /// data goes as JSON text, so an explicit null and deeply nested values arrive as they left.
    static func emit(_ send: String) -> String {
        """
        async (event, data) => {
            if (typeof event !== 'string') throw new TypeError('emit: pass an event name, such as comments.changed');
            const body = {event};
            if (data !== undefined) {
              body.data = JSON.stringify(data);
              if (body.data === undefined) throw new TypeError('emit: the data is not JSON');
              if (body.data.length > \(PageEvent.maxBytes)) throw new Error('\(PageEventError.tooLarge.message)');
            }
            await \(send);
          }
        """
    }

    /// invokeScript starts call `id` of `method` with `params` (JSON text) in the registration `token` names; `wait` is how
    /// long the host waits, in milliseconds. The answer arrives as a message (`Message.answer`).
    public static func invokeScript(id: Int, token: String, method: String, params: String, wait: Int) -> String {
        let quoted = [token, method, params].map { value in
            (try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        return "window.\(invokeFunction) && window.\(invokeFunction)(\(quoted[0]), \(quoted[1]), \(quoted[2]), \(wait), \(id));"
    }

    /// Message is what a page posted about its calls and events.
    public enum Message: Equatable, Sendable {
        /// hello is a document starting, or coming back from the back-forward cache.
        case hello(document: String)
        /// register offers `names` under `token`; no names takes the registration away. `id` settles the page's promise.
        case register(id: Int, document: String, token: String, names: [String])
        /// event is an `agterm.emit`, read, or the refusal its page's promise is rejected with.
        case event(id: Int, document: String, event: Result<PageEvent, PageEventError>)
        /// answer is call `call`'s outcome: a handler's answer as JSON text, or a failure with its code.
        case answer(call: Int, document: String, json: String?, code: String?, error: String?)
        /// invalid is a calls message the host cannot read; `id` settles the page's promise with a refusal.
        case invalid(id: Int, document: String)

        /// document is the document the message came from.
        public var document: String {
            switch self {
            case .hello(let document), .register(_, let document, _, _), .event(_, let document, _),
                 .answer(_, let document, _, _, _), .invalid(_, let document): document
            }
        }
    }

    /// message reads a calls message from a page, nil for any other message (a bridge request among them).
    public static func message(fromJSON json: String) -> Message? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let document = object["doc"] as? String else { return nil }
        if let call = object[answerKey] as? Int {
            let reply = object["reply"] as? [String: Any]
            return .answer(call: call, document: document, json: reply?["json"] as? String, code: reply?["code"] as? String,
                           error: reply?["error"] as? String)
        }
        guard let id = object[messageKey] as? Int else { return nil }
        guard let body = object["body"] as? [String: Any] else { return .invalid(id: id, document: document) }
        if body["hello"] as? Bool == true { return .hello(document: document) }
        if body.keys.contains("event") {
            guard let name = body["event"] as? String else { return .event(id: id, document: document, event: .failure(.invalidName)) }
            let data = body["data"]
            guard data == nil || data is String else { return .event(id: id, document: document, event: .failure(.invalidData)) }
            return .event(id: id, document: document, event: PageEvent.parse(name: name, json: data as? String))
        }
        guard let token = body["token"] as? String, let names = body["names"] as? [String] else { return .invalid(id: id, document: document) }
        return .register(id: id, document: document, token: token, names: names)
    }

    /// settleScript settles the page's promise `id`: true, or rejected with `refusal`.
    public static func settleScript(id: Int, refusal: String?) -> String {
        guard let refusal else { return "window.\(WindowsHtmlBridgeScripts.replyFunction)(\(id), null, true);" }
        return WindowsHtmlBridgeScripts.failureScript(id: id, error: refusal)
    }

    /// members is the `expose` and `emit` a local `--js` file page gets, with the function the host starts calls through.
    /// The token keeps a late call from a replaced handler; `encode` bounds the answer and rejects what JSON cannot carry,
    /// except undefined. `post` and `pending` are the bridge's numbered transport.
    static let members = """
        (() => {
          const doc = crypto.getRandomValues(new Uint32Array(4)).join('-');
          const send = (body) => post('\(messageKey)', {doc, body});
          const hello = () => window.chrome.webview.postMessage({\(messageKey): 0, doc, body: {hello: true}});
          const methods = new Map();
          const groups = new Map();
          const waiting = new Map();
          const oversized = new Error('the answer is larger than \(maxValueBytes) bytes');
          const plain = (value) => {
            if (value === null || typeof value !== 'object') return false;
            const proto = Object.getPrototypeOf(value);
            return proto === null || Object.getPrototypeOf(proto) === null;
          };
          const named = (name) => typeof name === 'string' && name !== '' && !/[\\s.:\\p{Cc}\\p{Cf}\\p{Cs}]/u.test(name);
          const expose = async (group, handlers) => {
            if (!named(group)) throw new TypeError('expose: the group needs a name without spaces, dots or colons');
            const entries = plain(handlers) ? Object.entries(handlers) : [];
            if (entries.length === 0) throw new TypeError('expose: pass a plain object of functions');
            for (const [name, run] of entries) {
              if (!named(name) || typeof run !== 'function') throw new TypeError(`expose: ${group}.${name} is not a named function`);
              if (methods.has(`${group}.${name}`)) throw new Error(`expose: ${group}.${name} is already registered`);
            }
            const token = crypto.getRandomValues(new Uint32Array(4)).join('-');
            const names = entries.map(([name]) => `${group}.${name}`);
            const drop = () => {
              if (groups.delete(token)) for (const name of names) methods.delete(name);
            };
            groups.set(token, names);
            for (const [name, run] of entries) methods.set(`${group}.${name}`, {token, run: (params) => run.call(handlers, params)});
            try {
              await send({token, names});
            } catch (error) {
              drop();
              throw error;
            }
            return async () => {
              drop();
              await send({token, names: []});
            };
          };
          try { hello(); } catch {}
          // back can bring a document back alive, after agterm forgot what it had registered
          addEventListener('pageshow', (event) => {
            if (!event.persisted) return;
            try { hello(); } catch {}
            for (const [token, names] of groups) send({token, names}).catch(() => {});
          });
          const encode = (value) => {
            const above = new Set();
            let length = 0;
            const sized = (text) => {
              length += text.length;
              if (length > \(maxValueBytes)) throw oversized;
              return text;
            };
            const write = (value) => {
              if (value === undefined) return sized('null');
              if (value === null || typeof value === 'boolean' || Number.isFinite(value)) return sized(JSON.stringify(value));
              if (typeof value === 'string') {
                if (value.length > \(maxValueBytes)) throw oversized;
                return sized(JSON.stringify(value));
              }
              const list = Array.isArray(value);
              if (!list && !plain(value)) throw new TypeError('the answer holds a value that is not JSON');
              if (above.has(value)) throw new TypeError('the answer refers to itself');
              above.add(value);
              sized('[]');
              const parts = [];
              const add = (key, item) => {
                if (parts.length > 0) sized(',');
                parts.push(key + write(item));
              };
              if (list) for (let i = 0; i < value.length; i += 1) add('', value[i]);
              else for (const key of Object.keys(value)) {
                const item = value[key];
                if (item !== undefined) add(sized(JSON.stringify(key) + ':'), item);
              }
              above.delete(value);
              return list ? `[${parts.join(',')}]` : `{${parts.join(',')}}`;
            };
            const json = write(value);
            if (new TextEncoder().encode(json).length > \(maxValueBytes)) throw oversized;
            return json;
          };
          const emit = \(emit("send(body)"));
          const describe = (error) => {
            try {
              return String(error instanceof Error ? error.message : error).slice(0, 1000);
            } catch {
              return 'the handler failed';
            }
          };
          const invoke = async (token, method, params) => {
            const entry = methods.get(method);
            if (!entry || entry.token !== token) return {code: 'no_method', error: `${method} is no longer registered`};
            try {
              return {json: encode(await entry.run(JSON.parse(params)))};
            } catch (error) {
              return {code: error === oversized ? 'too_large' : 'failed', error: describe(error)};
            }
          };
          const answer = (call, reply) => window.chrome.webview.postMessage({\(answerKey): call, doc, reply});
          Object.defineProperty(window, '\(invokeFunction)', {value: (token, method, params, wait, call) => {
            const now = performance.now();
            for (const [pendingCall, until] of waiting) if (until <= now) waiting.delete(pendingCall);
            if (waiting.size >= \(maxCalls)) return answer(call, {code: 'busy', error: 'the page has \(maxCalls) calls unfinished'});
            waiting.set(call, now + wait);
            invoke(token, method, params).then((reply) => {
              waiting.delete(call);
              answer(call, reply);
            });
          }});
          return {expose, emit};
        })()
        """
}
