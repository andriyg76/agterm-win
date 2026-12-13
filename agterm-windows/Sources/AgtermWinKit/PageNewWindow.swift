import Foundation
import agtermCore

/// PageNewWindow is a page's request for a new window (a `target=_blank` link, `window.open`). The WebView2 shim always
/// refuses the window itself and hands the request to the app on `token`. The app decides it as a Mac's
/// `HtmlOverlayRegistry` does, through agtermCore's `HtmlNavigationPolicy` (#600).
public struct PageNewWindow: Equatable, Sendable {
    /// token is the message token the shim reserves for these requests. `nt_page_execute` tokens count up from 1 and
    /// served requests are negative, so a page's own `postMessage` (token 0) can never pose as one.
    public static let token = Int64.max

    public let url: URL
    public let userActivated: Bool

    public init(url: URL, userActivated: Bool) {
        self.url = url
        self.userActivated = userActivated
    }

    /// parse reads the shim's `{"url":"…","user":true|false}`; nil for anything else.
    public static func parse(_ json: String) -> PageNewWindow? {
        struct Wire: Decodable {
            let url: String
            let user: Bool
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)), let url = URL(string: wire.url) else { return nil }
        return PageNewWindow(url: url, userActivated: wire.user)
    }

    /// decision is what `overlay` may do with this window: `openExternal` only for a user-activated http(s) link, and never
    /// from a text page; a Mac cancels every other new window.
    public func decision(for overlay: HtmlOverlay) -> HtmlNavigationDecision {
        HtmlNavigationPolicy.decide(HtmlNavigationAction(url: url, target: .newWindow, userActivated: userActivated), overlay: overlay)
    }

    /// prompt asks before `openExternal`, worded as the Mac's `SystemBrowser.confirm`. Cancel comes first and is the
    /// default, so typing meant for the page cannot approve a surprise prompt.
    public var prompt: AppDialog {
        AppDialog(title: "Open \(HtmlSource.origin(of: url) ?? url.absoluteString) in your browser?", message: url.absoluteString,
                  buttons: [ControlAskButton(id: Self.cancel, label: "Cancel"), ControlAskButton(id: Self.open, label: "Open")],
                  defaultID: Self.cancel, cancelID: Self.cancel)
    }

    public static let open = "open"
    public static let cancel = "cancel"
}
