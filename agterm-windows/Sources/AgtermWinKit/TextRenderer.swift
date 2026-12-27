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

    /// markdownVariable picks the renderer of a markdown page (#862 step 2) over every other rule.
    public static let markdownVariable = "AGTERM_MARKDOWN_RENDERER"

    /// markdown is the renderer of a markdown page: the one `environment` names, else WebView2 while a screen reader runs
    /// and native otherwise. The native page's UI Automation (RichEdit's) reports no heading StyleId, so a screen reader
    /// could not move between headings there as it does in WebView2; until the page answers StyleId itself (#834) a
    /// screen reader keeps the WebView2 page. Text and log pages have no headings and stay native.
    public static func markdown(_ environment: [String: String], screenReader: Bool) -> TextRenderer {
        if let value = environment[markdownVariable]?.trimmingCharacters(in: .whitespaces).lowercased(),
           let named = TextRenderer(rawValue: value) { return named }
        return screenReader ? .web : .native
    }
}
