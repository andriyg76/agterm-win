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

}

/// SidebarInfoLine is an info line as NtSidebarEntry takes it: the spans' text, NUL-terminated, and four words per run,
/// its UTF-16 length, style flags, and color for the light and the dark chrome. A run is a span, or the part of one that
/// `symbol` marks: characters a Mac draws as text that Windows' font fallback would draw as color emoji (✔ without VS16).
public struct SidebarInfoLine: Equatable, Sendable {
    public static let bold: UInt32 = 1, italic: UInt32 = 2, code: UInt32 = 4, dim: UInt32 = 8, colored: UInt32 = 16, symbol: UInt32 = 32

    public let text: [UInt16]
    public let runs: [UInt32]

    /// nil for no info, or one with no text, which draws no line
    public init?(_ info: SessionInfo?) {
        self.init(spans: info?.spans ?? [])
    }

    /// init(plain:) is a line of `text` as written, nil when it is empty
    public init?(plain text: String) {
        self.init(spans: [SessionInfoSpan(text: text)])
    }

    private init?(spans all: [SessionInfoSpan]) {
        let spans = all.filter { !$0.text.isEmpty }
        guard !spans.isEmpty else { return nil }
        text = spans.flatMap(\.text.utf16) + [0]
        var runs: [UInt32] = []
        for span in spans {
            let flags = (span.bold ? Self.bold : 0) | (span.italic ? Self.italic : 0) | (span.code ? Self.code : 0)
                | (span.dim ? Self.dim : 0) | (span.color != nil ? Self.colored : 0)
            let tint = span.color.map(TintValue.named)
            for (length, symbol) in Self.pieces(span.text) {
                runs += [UInt32(length), flags | (symbol ? Self.symbol : 0), tint?.rgb(dark: false) ?? 0, tint?.rgb(dark: true) ?? 0]
            }
        }
        self.runs = runs
    }

    public var runCount: Int32 { Int32(runs.count / 4) }

    /// pieces splits text into UTF-16 lengths of text-symbol and other characters, as SidebarInfoCellView's emojiRuns tells
    /// a text-default emoji from a color one
    static func pieces(_ text: String) -> [(Int, Bool)] {
        var pieces: [(Int, Bool)] = []
        for character in text {
            let scalars = character.unicodeScalars
            let first = scalars.first!
            let symbol = !first.isASCII && first.properties.isEmoji
                && (scalars.contains("\u{FE0E}") || !(first.properties.isEmojiPresentation || scalars.contains("\u{FE0F}")))
            let length = character.utf16.count
            if let last = pieces.last, last.1 == symbol {
                pieces[pieces.count - 1].0 += length
            } else {
                pieces.append((length, symbol))
            }
        }
        return pieces
    }
}
