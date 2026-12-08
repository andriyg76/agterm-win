import Foundation

/// WindowsPageFiles is the page side of `--accept-files` over WebView2 (upstream #1144, the Mac's `HtmlOverlayFileDrop`):
/// a drop or paste of files or an image is stopped before the page sees it and posted to agterm, which answers the
/// page's one pending wait with the paths, so its `agterm:files` listener runs without a user gesture, as on a Mac.
/// WebView2's `postMessage` has no reply, so a wait is numbered and settled by `replyScript` like a bridge request; a
/// drop's files ride along through `postMessageWithAdditionalObjects`, and the shim reads their paths from them.
public enum WindowsPageFiles {
    /// Message is what an accepting page posted.
    public enum Message: Equatable, Sendable {
        /// wait arms the page's next delivery.
        case wait(Int)
        /// gesture is a drop, with its viewport point in CSS pixels and the dropped files' paths, or a paste, which
        /// agterm reads off the clipboard itself.
        case gesture(Kind, x: Double?, y: Double?, paths: [String])
    }

    public enum Kind: String, Sendable {
        case drop, paste
    }

    static let waitKey = "agtermFilesWait"
    static let gestureKey = "agtermFilesGesture"
    static let replyFunction = "__agtermFilesReply"
    /// changed retires a wait a newer one replaced; the page arms again on it.
    public static let changed = "document changed"
    public static let notReady = "the page isn't ready to receive files"

    // the first wait arms at DOMContentLoaded, once deferred and module scripts have registered their listeners, in the
    // capture phase so a page stopping that event cannot suppress it; a page back from the history cache arms a fresh
    // one. The drop and paste listeners are on window in the capture phase and installed before any page script, so
    // the page never sees a file or an image; text and links go on to it as before
    public static let script = """
        (() => {
          if (window.\(replyFunction)) return;
          const webview = window.chrome && window.chrome.webview;
          if (!webview) return;
          let loop = 0;
          let next = 0;
          const waits = new Map();
          const arm = () => {
            next += 1;
            waits.set(next, ++loop);
            webview.postMessage({\(waitKey): next});
          };
          Object.defineProperty(window, '\(replyFunction)', {value: (id, error, files) => {
            const mine = waits.get(id);
            waits.delete(id);
            if (mine !== loop) return;
            if (error === null) {
              window.dispatchEvent(new CustomEvent('agterm:files', {detail: files}));
              arm();
            } else if (error === '\(changed)') {
              arm();
            }
          }});
          const offersFiles = (data) => !!data && Array.from(data.types || []).includes('Files');
          const hold = (event) => {
            if (!offersFiles(event.dataTransfer)) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            event.dataTransfer.dropEffect = 'copy';
          };
          window.addEventListener('dragenter', hold, true);
          window.addEventListener('dragover', hold, true);
          window.addEventListener('drop', (event) => {
            if (!offersFiles(event.dataTransfer)) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            const message = {\(gestureKey): 'drop', x: event.clientX, y: event.clientY};
            const files = Array.from(event.dataTransfer.files || []);
            if (files.length && webview.postMessageWithAdditionalObjects) webview.postMessageWithAdditionalObjects(message, files);
            else webview.postMessage(message);
          }, true);
          window.addEventListener('paste', (event) => {
            if (!offersFiles(event.clipboardData)) return;
            event.preventDefault();
            event.stopImmediatePropagation();
            webview.postMessage({\(gestureKey): 'paste'});
          }, true);
          window.addEventListener('pagehide', () => { loop++; });
          window.addEventListener('pageshow', (event) => { if (event.persisted) arm(); });
          window.addEventListener('DOMContentLoaded', arm, {once: true, capture: true});
        })();
        """

    /// message reads an accepting page's post; the shim wraps one carrying files as `{"agtermPaths": [...], "message": …}`.
    /// Nil for any other message, a bridge request included.
    public static func message(fromJSON json: String) -> Message? {
        guard var object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return nil }
        var paths: [String] = []
        if let wrapped = object["message"] as? [String: Any], let carried = object["agtermPaths"] as? [String] {
            object = wrapped
            paths = carried
        }
        if let id = object[waitKey] as? Int { return .wait(id) }
        guard let name = object[gestureKey] as? String, let kind = Kind(rawValue: name) else { return nil }
        return .gesture(kind, x: object["x"] as? Double, y: object["y"] as? Double, paths: paths)
    }

    /// deliverScript answers wait `id` with the paths of one drop or paste, valid where the page's bridge runs.
    public static func deliverScript(id: Int, paths: [String], kind: Kind, x: Double?, y: Double?) -> String {
        var detail: [String: Any] = ["paths": paths, "kind": kind.rawValue]
        if kind == .drop, let x, let y {
            detail["x"] = x
            detail["y"] = y
        }
        let data = (try? JSONSerialization.data(withJSONObject: detail, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return "window.\(replyFunction)(\(id), null, \(String(decoding: data, as: UTF8.self)));"
    }

    /// retireScript ends wait `id` with `reason`; `changed` makes the page arm again.
    public static func retireScript(id: Int, reason: String) -> String {
        let quoted = (try? JSONSerialization.data(withJSONObject: reason, options: .fragmentsAllowed)).map { String(decoding: $0, as: UTF8.self) }
        return "window.\(replyFunction)(\(id), \(quoted ?? "\"page closed\""), null);"
    }
}
