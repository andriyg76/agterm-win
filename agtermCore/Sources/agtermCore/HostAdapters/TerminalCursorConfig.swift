/// TerminalCursorConfig is the cursor a host that draws its own terminal starts every screen with, resolved down the
/// chain a Mac's libghostty loads: agterm's bundled `cursor-style = block`, then a `cursor-style` and
/// `cursor-style-blink` in the user's ghostty.conf, then Settings ▸ Appearance's Cursor shape and Cursor blink, which
/// load last (`AppSettings.ghosttyConfigLines`) and win wherever they pick something other than Default. A program's
/// DECSCUSR still overrides the result until it resets the cursor. Fork delta: macOS hands the chain to libghostty as
/// config files; only agterm-win resolves it here.
public struct TerminalCursorConfig: Equatable, Sendable {
    /// Shape is a ghostty `cursor-style` name. `blockHollow` is reachable only from ghostty.conf, as on macOS.
    public enum Shape: String, CaseIterable, Sendable {
        case block
        case bar
        case underline
        case blockHollow = "block_hollow"
    }

    /// shape is the shape DECSCUSR 0, a reset and a fresh screen take.
    public var shape: Shape
    /// blink is ghostty's `?bool` for `cursor-style-blink`: nil blinks and lets DEC mode 12 change it, an explicit value
    /// fixes it until a DECSCUSR picks another.
    public var blink: Bool?

    /// blinkInterval is libghostty's blink half-period in seconds, the time the cursor stays shown, then hidden.
    public static let blinkInterval = 0.6

    public init(shape: Shape = .block, blink: Bool? = nil) {
        self.shape = shape
        self.blink = blink
    }

    /// resolve layers the Settings choice over ghostty.conf's `cursor-style` and `cursor-style-blink` (nil when the files
    /// set none). A Settings shape this version does not offer reads as Default, as `effectiveCursorStyle` does.
    public static func resolve(settings: AppSettings, configStyle: Shape?, configBlink: Bool?) -> TerminalCursorConfig {
        let picked = settings.effectiveCursorStyle.flatMap { Shape(rawValue: $0.rawValue) }
        return TerminalCursorConfig(shape: picked ?? configStyle ?? .block, blink: settings.cursorBlink ?? configBlink)
    }

    /// startsBlinking is the DEC mode 12 a fresh screen and DECSCUSR 0 take: `blink`, else ghostty's default, blinking.
    public var startsBlinking: Bool { blink ?? true }
}
