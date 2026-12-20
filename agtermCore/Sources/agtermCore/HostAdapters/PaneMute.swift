/// PaneMute decides how strongly a host washes one terminal pane with its own background color, which fades the text
/// and leaves the background as it was: the unfocused pane of a shown split, and every pane of a session behind a
/// floating overlay, as a Mac's `paneDim` and `backdropWash` do. Both use the one opacity, so a pane under both is washed
/// once, never twice. Fork delta: macOS decides this in its SwiftUI views; only agterm-win reads it.
public enum PaneMute {
    /// opacity is the wash over one pane, 0 for none. `strength` is `AppSettings.inactivePaneMuteStrength`; `splitShown`
    /// is whether the pane's session shows its split, `focused` whether this pane holds the split's focus, and `backdrop`
    /// whether a floating overlay is up over the session. `windowOpacity` scales the wash as a Mac's `muteWashOpacity`
    /// does over a translucent window; 1 for an opaque one.
    public static func opacity(strength: Int?, splitShown: Bool, focused: Bool, backdrop: Bool, windowOpacity: Double = 1) -> Double {
        guard backdrop || (splitShown && !focused) else { return 0 }
        return AppSettings.muteOpacity(strength: strength ?? AppSettings.defaultInactivePaneMuteStrength) * windowOpacity
    }

    /// backdrop is whether an overlay over a session washes the panes around it: a program or page overlay that is shown
    /// and floats (a size under 100%), as a Mac's `OverlayPanelStyle.backdrop`. A full overlay hides the panes, and a HUD
    /// is passive, so neither washes.
    public static func backdrop(shown: Bool, sizePercent: Int?, hud: Bool = false) -> Bool {
        shown && !hud && (sizePercent ?? 100) < 100
    }
}
