import Foundation
import agtermCore

extension StatusKeystroke {
    /// typed is what typed `text` means to the glyph: Escape or Ctrl-C interrupts, a line ending submits; nil for
    /// nothing typed, which clears nothing, as an empty `session.type` does not on a Mac.
    public static func typed(_ text: String) -> StatusKeystroke? {
        if text.isEmpty { return nil }
        if text == "\u{1B}" || text == "\u{03}" { return .interrupt }
        return text.contains(where: \.isNewline) ? .submit : .other
    }
}

/// StatusGlyph is how the sidebar and title bar draw a status: a character for its shape and an RGB tint.
public enum StatusGlyph {
    /// character draws each `StatusShape` with a glyph Segoe UI's fallback fonts carry.
    public static func character(_ shape: StatusShape) -> String {
        switch shape {
        case .circle: "●"
        case .square: "■"
        case .triangle: "▲"
        case .triangleDown: "▼"
        case .play: "▶"
        case .diamond: "◆"
        case .capsule: "⬬"
        case .seal: "✹"
        case .star: "★"
        case .bolt: "ϟ"
        case .bell: "🔔"
        case .checkmark: "✔"
        }
    }

    /// rgb is the per-call color, else the Mac app's default tint for the status; nil for idle, which draws nothing.
    public static func rgb(_ indicator: AgentIndicator) -> UInt32? {
        if let color = indicator.color, let value = UInt32(color.dropFirst(), radix: 16) { return value }
        switch indicator.status {
        case .idle: return nil
        case .active: return 0xDBD9E6
        case .blocked: return 0xFF9F0A
        case .completed: return 0x30D158
        }
    }

    /// pulsePeriod is a pulsing glyph's fade out and back in: a Mac's autoreversing 0.5 s opacity animation.
    public static let pulsePeriod: UInt64 = 1000

    /// pulseLevel is how far a pulsing glyph has faded into its row's background at `milliseconds`, 0 to 255: linearly
    /// down to a Mac's 0.2 opacity and back, as a `CABasicAnimation`'s default timing does.
    public static func pulseLevel(milliseconds: UInt64) -> Int32 {
        let phase = Double(milliseconds % pulsePeriod) / Double(pulsePeriod)
        let faded = (phase < 0.5 ? phase : 1 - phase) * 2 * (1 - 0.2)
        return Int32((faded * 255).rounded())
    }

    /// infoText is an info line as plain text, the spans' styling dropped.
    public static func infoText(_ info: SessionInfo?) -> String? {
        info.map { $0.spans.map(\.text).joined() }
    }
}
