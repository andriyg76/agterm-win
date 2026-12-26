import AgtermWinKit
import Foundation
import agtermCore

/// OverlayPage is a page an overlay frame shows under its strip, whichever renderer draws it, as upstream's protocol of
/// that name: the frame places and focuses it, and the shell reads its state and steers it through these.
@MainActor
protocol OverlayPage: AnyObject {
    /// usesSavedStore is true for a page built on the saved browser store.
    var usesSavedStore: Bool { get }
    /// textSteps is the loaded text page a control step goes to, nil for any other page.
    var textSteps: (any TextPageSteps)? { get }
    /// holdsFocus is true while the page itself takes the keys.
    var holdsFocus: Bool { get }
    /// history is where the page's history can go.
    var history: (back: Bool, forward: Bool) { get }
    /// onEscape takes an Esc or Ctrl+. the page left unhandled (PageEscapeKeys); onReload F5 or Ctrl+R, onFind Ctrl+F,
    /// onChord an app chord and onZoom a zoom the user made in the page.
    var onEscape: (() -> Void)? { get set }
    var onReload: (() -> Void)? { get set }
    var onFind: (() -> Void)? { get set }
    var onChord: ((Chord) -> Void)? { get set }
    var onZoom: ((Double) -> Void)? { get set }

    func move(x: Int32, y: Int32, width: Int32, height: Int32)
    func focus()
    /// keysOff is upstream #1176's failed page: while the page's model reads failed, the app's chords work over it, a
    /// bare Esc or Ctrl+. closes it as `PageEscapeKeys`, and its document under the error gets no keys.
    func keysOff(_ off: Bool)
    func setOnScreen(_ onScreen: Bool)
    /// applyTheme gives later documents `theme`; true when the page wears it as its look and so should show its document
    /// again. Nothing runs in the live document.
    func applyTheme(_ theme: HtmlOverlayTheme) -> Bool
    func setZoom(_ zoom: Double)
    func focusSearch()
    func loadState() -> HtmlLoadState
    func documentTitle() -> String?
    func loadError() -> String?
    /// address is what the page shows now, nil before it shows anything or while it shows a document the app generated.
    func address() -> URL?
    /// go steps the history back or forward; false when there is nowhere to go.
    func go(back: Bool) -> Bool
    func reload()
    func close()
}

/// TextPageSteps is a loaded text page's one-shot moves, whichever renderer draws it, as upstream's: each records what
/// the page reached in the model before it answers, so state read right after never lags the page; nil before the page
/// is ready.
@MainActor
protocol TextPageSteps: AnyObject {
    /// step moves to the next or previous match of the page's query.
    func step(forward: Bool) async -> TextPageStep?
    /// stepChange moves a diff page to its next or previous change.
    func stepChange(forward: Bool) async -> TextPageStep?
    /// goFile shows a diff page's file, `target` being its number from 1 or its path.
    func goFile(_ target: String) async -> TextPageStep?
    /// hideSearch hides the page's Find for a control close.
    func hideSearch()
}

/// TextPageDriver reads a text page's file and keeps its renderer in step with the model: `TextPageController` for the
/// WebView2 page, `NativeTextController` for the native one.
@MainActor
protocol TextPageDriver: TextPageSteps {
    /// load reads the file again when `fresh`, else shows what it read last, as a theme change does.
    func load(fresh: Bool)
    /// apply pushes what the model changed since the page last saw it.
    func apply()
    func stop()
}

extension TextPageDriver {
    func load() { load(fresh: true) }
}
