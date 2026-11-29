import Foundation

/// HudPainter is macOS's `hud.sh` in Swift: it turns the body `HudLayout.renderedBody` writes into the bytes one paint
/// of the panel's terminal takes. agterm-win has no POSIX shell to run the script, so it feeds these bytes itself.
public enum HudPainter {
    public struct Frame: Equatable, Sendable {
        /// output clears the panel and draws the whole frame in one write, as the script's tick does.
        public let output: String
        /// interval is the seconds until the next tick; it matters only while `spins`.
        public let interval: Double
        public let spins: Bool
    }

    static let csi = "\u{1b}["
    /// hideCursor is written once, before the first frame.
    public static let hideCursor = csi + "?25l"

    /// frame is the paint for `tick` (the script's `frame` counter) of `body`.
    public static func frame(_ body: String, tick: Int) -> Frame {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let header = lines.isEmpty ? [] : lines.removeFirst().split(separator: " ").map(String.init)
        if lines.last == "" { lines.removeLast() }
        func field(_ index: Int) -> String? { header.indices.contains(index) ? header[index] : nil }
        func whole(_ index: Int) -> Int? {
            guard let text = field(index), !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber) else { return nil }
            return Int(text)
        }
        let columns = whole(0) ?? 40, rows = whole(1) ?? 5
        let interval = field(4).flatMap { $0.allSatisfy { $0.isNumber || $0 == "." } ? Double($0) : nil } ?? 0.5
        let foreground = field(5).flatMap { $0.allSatisfy { $0.isNumber || $0 == ";" } && !$0.isEmpty ? csi + $0 + "m" : nil } ?? ""
        let blockWidth = whole(6) ?? 0
        let frames = Array(header.dropFirst(7))
        let spins = field(2) == "1" && !frames.isEmpty
        let glyph = spins ? frames[tick % frames.count] : ""

        let down = csi + "E"
        var block = "", separator = "", attribute = "", count = 0, first = true
        for line in lines {
            count += 1
            block += separator
            separator = down
            if blockWidth > 0 {
                let prefix = spins && first ? glyph + " " : ""
                first = false
                guard !(prefix + line).isEmpty else { continue }
                let left = (columns - blockWidth) / 2
                if left > 0 { block += "\(csi)\(left)C" }
                block += prefix + line
                continue
            }
            if line.isEmpty {
                attribute = csi + "2m"
                continue
            }
            let prefix = spins && first ? glyph + " " : ""
            first = false
            let left = (columns - line.unicodeScalars.count - prefix.unicodeScalars.count) / 2
            if left > 0 { block += "\(csi)\(left)C" }
            block += attribute + prefix + line
        }
        let top = max((rows - count) / 2, 0)
        let output = csi + "0m" + csi + "H" + csi + "J" + foreground + String(repeating: down, count: top) + block + csi + "0m"
        return Frame(output: output, interval: interval, spins: spins)
    }
}
