import Foundation
import agtermCore

/// TextRenderer is what draws a text or log page (#862): the native RichEdit page or the WebView2 one it replaces.
/// `AGTERM_TEXT_RENDERER` picks it, a hidden switch kept for side-by-side measurements, the renderers' parity case and a
/// way out should the native page break after a release; Settings has no such option.
public enum TextRenderer: String, Sendable, Equatable {
    case native
    case web

    /// variable is the environment variable that picks the renderer.
    public static let variable = "AGTERM_TEXT_RENDERER"
    /// standard is the renderer a page gets when the variable names none.
    public static let standard = TextRenderer.native

    /// chosen is the renderer `environment` names, `standard` for an unset or unknown value.
    public static func chosen(_ environment: [String: String]) -> TextRenderer {
        guard let value = environment[variable]?.trimmingCharacters(in: .whitespaces).lowercased() else { return standard }
        return TextRenderer(rawValue: value) ?? standard
    }

    /// draws is true when a page of `kind` showing `file` goes to this renderer: the native one takes text and log pages,
    /// a local file or one another host serves, and leaves every other page to WebView2, a patch included until it draws
    /// a diff's changes and files.
    public func draws(_ kind: HtmlPageKind, file: String? = nil) -> Bool {
        self == .native && kind == .text && !(file.map { TextPage.isDiff(file: $0) } ?? false)
    }
}
