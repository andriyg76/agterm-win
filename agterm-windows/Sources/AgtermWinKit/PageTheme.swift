import Foundation
import agtermCore

/// PageTheme is the terminal theme as page overlays wear it, a Mac's `HtmlOverlayRegistry.theme(backgroundColor:)` and
/// `HtmlOverlayPage.styled` for WebView2; the rule itself stays in agtermCore's `HtmlOverlayTheme`.
public enum PageTheme {
    /// theme converts `terminal`, the built-in colors where it sets none; a palette slot it leaves out stays empty. The
    /// overlay's own `--background-color` (`#rrggbb`) replaces the theme background.
    public static func theme(_ terminal: TerminalTheme?, overlayBackground: String? = nil) -> HtmlOverlayTheme {
        let own = overlayBackground.flatMap { WatermarkConfig.isValidColorHex($0) ? UInt32($0.dropFirst(), radix: 16) : nil }
        let background = own ?? terminal?.background ?? ChromePalette.defaultBackground
        let foreground = terminal?.foreground ?? ChromePalette.defaultForeground
        let palette = terminal.map { theme in (0..<16).map { theme.palette[$0].map(hex) ?? "" } } ?? []
        return HtmlOverlayTheme(background: hex(background), foreground: hex(foreground),
                                dark: ThemeBrightness.isDark(red: component(background, 16), green: component(background, 8),
                                                             blue: component(background, 0)),
                                palette: palette)
    }

    /// styled is whether a page wears the theme as its look, not only as variables: a markdown, text or document page,
    /// and an HTML file page that drives the control API.
    public static func styled(_ page: HtmlOverlay) -> Bool {
        if [.markdown, .text, .document].contains(page.source.kind) { return true }
        switch page.source {
        case .file: return true
        case .replica(_, .html): return page.replicaOf != nil
        default: return false
        }
    }

    /// script is `theme`'s document-start script, which leaves a document that already has the style alone, so the
    /// copy run once the DOM is parsed, for a page with scripts off, adds nothing to one that ran it at creation.
    public static func script(_ theme: HtmlOverlayTheme, styled: Bool) -> String {
        "if (!document.getElementById('agterm-theme')) {\n\(theme.script(themed: styled))\n}"
    }

    static func hex(_ color: UInt32) -> String { String(format: "#%06x", color & 0xFFFFFF) }

    private static func component(_ color: UInt32, _ shift: UInt32) -> Double { Double(color >> shift & 0xFF) / 255 }
}
