import Foundation

/// ReviewPageShell is upstream's review page (`Resources/review`, the iPhone's and `--render`'s) made to run in WebView2.
/// WebView2 has no content world, so the shell's policy runs no script of the document at all, and agterm's scripts come
/// only through `ExecuteScript` at DOMContentLoaded, which no policy stops; a locked page (`nt_page_lock`) on its own
/// served origin keeps everything else out. The adapter gives the bundle the WebKit calls it was written against.
public enum ReviewPageShell {
    /// host is the served origin of one review's page; `.invalid` never resolves, and the lock answers it from the app.
    public static func host(for id: UUID) -> String { "\(id.uuidString.lowercased()).agterm-review.invalid" }

    /// shell is upstream's `ReviewPageDocument.shell` with the theme's style element ready for `theme` messages.
    public static func shell(style: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; \
        font-src data:; media-src data:; base-uri 'none'; form-action 'none'">\
        <meta name="viewport" content="width=device-width, initial-scale=1"><style id="agterm-theme"></style>\
        <style>\(style)</style></head><body><div id="sheet"></div></body></html>
        """
    }

    /// script is what runs in the page: the adapter first, then upstream's bundle in the Mac's order.
    public static func script(bundle: [String]) -> String? {
        guard !bundle.isEmpty, bundle.allSatisfy({ !$0.isEmpty }) else { return nil }
        return ([adapter] + bundle).joined(separator: ";\n")
    }

    /// bundleFiles are upstream's in the order `MarkdownAssets` joins them.
    public static let bundleFiles = ["markdown/markdown-it-14.1.0.min.js", "markdown/highlight-11.11.1.min.js", "review/shared.js",
                                     "review/document.js", "review/diff.js", "review/render.js"]
    public static let styleFiles = ["markdown/page.css", "review/review.css"]

    /// Assets are the bundle's files under `root`, which holds `markdown` and `review`, read once; a missing script leaves
    /// `script` nil, which fails the page rather than showing an empty one.
    public struct Assets: Sendable {
        public let script: String?
        public let style: String

        public init(root: URL) {
            func read(_ name: String) -> String { (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? "" }
            script = ReviewPageShell.script(bundle: bundleFiles.map(read))
            style = styleFiles.map(read).joined(separator: "\n")
        }
    }

    /// call is a message for the adapter: `load`, `state`, `unanswered`, `list`, `theme` take `argument`; `last` takes a
    /// flush number and a request id; `back`, `toggleNotes` and `fileNote` take nothing.
    public static func call(_ name: String, argument: String? = nil, flush: Int? = nil, request: Int? = nil) -> String {
        var json = #"{"agtermReview":"\#(name)""#
        if let argument { json += #","arg":\#(argument)"# }
        if let flush { json += #","flush":\#(flush)"# }
        if let request { json += #","id":\#(request)"# }
        return json + "}"
    }

    /// adapter carries the bundle's `webkit.messageHandlers.agtermReview` over `chrome.webview` inside an `agtermReview`
    /// envelope, runs the app's calls in order (a `state` never meets a `load` still laying out), answers `last` at once
    /// and a call with an id with `done` or `failed` once it is over, and turns Ctrl+Enter and Ctrl+click into the ⌘
    /// forms the bundle reads, since Windows has no ⌘ and Win+Enter is the system's.
    static let adapter = #"""
    (() => {
      const webview = window.chrome && window.chrome.webview;
      if (!webview || window.agtermReviewAdapter) return;
      window.agtermReviewAdapter = true;
      const post = (message) => webview.postMessage({agtermReview: message});
      window.webkit = {messageHandlers: {agtermReview: {postMessage: post}}};
      let chain = Promise.resolve();
      const page = () => window.agtermReview;
      const ordered = {
        load: (m) => page().load(m.arg),
        state: (m) => page().state(m.arg),
        unanswered: (m) => page().unanswered(m.arg),
        list: (m) => page().list(m.arg),
        back: () => page().back(),
        toggleNotes: () => page().toggleNotes(),
        fileNote: () => page().fileNote(),
        theme: (m) => {
          const style = document.getElementById('agterm-theme');
          if (style) style.textContent = m.arg;
          return page().theme();
        },
      };
      webview.addEventListener('message', (event) => {
        const m = event.data;
        if (!m || typeof m.agtermReview !== 'string' || !page()) return;
        // last answers at once, as callAsyncJavaScript does on a Mac: a flush must not wait behind a long layout
        if (m.agtermReview === 'last') {
          let answer = {};
          try { answer = page().last(m.flush || 0) || {}; } catch (e) { answer = {}; }
          return post({do: 'last', id: m.id, editor: answer.editor, text: answer.text});
        }
        const run = ordered[m.agtermReview];
        if (!run) return;
        // a call with an id is answered once it is over, as an awaited callAsyncJavaScript returns
        chain = chain.then(() => run(m)).then(() => { if (m.id !== undefined) post({do: 'done', id: m.id}); })
          .catch((e) => post({do: 'failed', id: m.id, call: m.agtermReview, error: String(e && e.message)}));
      });
      const plain = (e) => !e.metaKey && !e.altKey && !e.shiftKey;
      // Ctrl+W and Ctrl+. are a Mac's ⌘W and ⌘.: a step back, the open note, list or card first, and at last the review
      window.addEventListener('keydown', (e) => {
        if (!['w', 'W', '.'].includes(e.key) || !e.ctrlKey || !plain(e) || e.isComposing) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!e.repeat) chain = chain.then(() => ordered.back());
      }, true);
      window.addEventListener('keydown', (e) => {
        if (e.key !== 'Enter' || !e.ctrlKey || !plain(e) || e.isComposing) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        e.target.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', code: 'Enter', metaKey: true, repeat: e.repeat,
          bubbles: true, cancelable: true}));
      }, true);
      window.addEventListener('click', (e) => {
        if (!e.ctrlKey || !plain(e)) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        e.target.dispatchEvent(new MouseEvent('click', {clientX: e.clientX, clientY: e.clientY, screenX: e.screenX, screenY: e.screenY,
          button: e.button, metaKey: true, bubbles: true, cancelable: true}));
      }, true);
      // the editor's hint names the Mac's keys; only what was added is searched, since a long document adds every block
      const reword = (hint) => {
        if (hint.textContent.includes('⌘↵')) hint.textContent = hint.textContent.replace('⌘↵', 'Ctrl+Enter').replace('esc', 'Esc');
      };
      new MutationObserver((records) => {
        for (const r of records) {
          for (const n of r.addedNodes) {
            if (n.nodeType !== 1) continue;
            if (n.classList.contains('hint')) reword(n);
            else if (n.firstElementChild) n.querySelectorAll('.hint').forEach(reword);
          }
        }
      }).observe(document.documentElement, {childList: true, subtree: true});
    })();
    """#
}
