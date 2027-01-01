import Foundation
import agtermCore

/// PageTheme is the terminal theme as page overlays wear it, a Mac's `HtmlOverlayRegistry.theme(backgroundColor:)` for
/// WebView2; the theme and which pages wear it (`HtmlSource.themed(linked:)`) stay in agtermCore.
public enum PageTheme {
    /// theme converts `terminal`, the built-in colors where it sets none; a palette slot it leaves out stays empty. The
    /// overlay's own `--background-color` (`#rrggbb`) replaces the theme background. `sidebar` is the sidebar's color as
    /// drawn, `--agterm-sidebar-background`, which the overlay's own background leaves as it is (upstream #1501).
    public static func theme(_ terminal: TerminalTheme?, overlayBackground: String? = nil, sidebar: UInt32? = nil) -> HtmlOverlayTheme {
        let own = overlayBackground.flatMap { WatermarkConfig.isValidColorHex($0) ? UInt32($0.dropFirst(), radix: 16) : nil }
        let background = own ?? terminal?.background ?? ChromePalette.defaultBackground
        let foreground = terminal?.foreground ?? ChromePalette.defaultForeground
        return HtmlOverlayTheme(background: hex(background), foreground: hex(foreground), sidebarBackground: sidebar.map(hex),
                                dark: ThemeBrightness.isDark(red: component(background, 16), green: component(background, 8),
                                                             blue: component(background, 0)),
                                palette: palette(terminal))
    }

    /// script is `theme`'s document-start script for WebView2, which runs it before the parser creates `<html>`: it waits
    /// for that element, and the parser checks microtasks before the page's first script. It leaves a document that already
    /// has the style alone, so the copy run once the DOM is parsed, for a page with scripts off, adds nothing.
    public static func script(_ theme: HtmlOverlayTheme, styled: Bool) -> String {
        """
        (() => {
          const apply = () => {
            if (document.getElementById('agterm-theme')) return;
        \(theme.script(themed: styled))
          };
          if (document.documentElement) return apply();
          new MutationObserver((_, observer) => {
            if (!document.documentElement) return;
            observer.disconnect();
            apply();
          }).observe(document, {childList: true});
        })();
        """
    }

    /// palette is `terminal`'s first 16 slots, empty where it sets none, and no slots without a theme.
    static func palette(_ terminal: TerminalTheme?) -> [String] {
        terminal.map { theme in (0..<16).map { theme.palette[$0].map(hex) ?? "" } } ?? []
    }

    static func hex(_ color: UInt32) -> String { String(format: "#%06x", color & 0xFFFFFF) }

    private static func component(_ color: UInt32, _ shift: UInt32) -> Double { Double(color >> shift & 0xFF) / 255 }
}
