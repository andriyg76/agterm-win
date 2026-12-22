import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// A HUD panel's links in UI Automation (#863, #834): what a Ctrl+click reaches, handed to the shim each time the
/// panel's text changes.
extension NativeTerminal {
    struct AccessLink: Equatable {
        var text: String
        var target: String
        var line: Int32
        var first: Int32
        var last: Int32
        /// rows is how many rows the link spans, first to last being their union and `end` the last row's last column.
        var rows: Int32 = 1
        var end: Int32
    }

    /// accessLinks are the links a passive terminal shows, each once, in reading order: exactly what a Ctrl+click opens.
    func accessLinks() -> [AccessLink] {
        var found: [AccessLink] = []
        var previousEnd: Int32 = -1
        for line in 0..<lineCount {
            let cells = runes(line: line)
            let start = Int32(cells.firstIndex { $0 != 0 && $0 != 32 } ?? cells.count)
            defer { previousEnd = Int32(cells.lastIndex { $0 != 0 && $0 != 32 } ?? -1) }
            var column: Int32 = 0
            while column < Int32(cells.count) {
                let rune = cells[Int(column)]
                guard rune != 0, rune != 32, rune != TerminalLink.wideTail, let link = link(line: line, column: column) else {
                    column += 1
                    continue
                }
                var last = column
                if let target = hyperlink(line: line, column: column) {
                    last = hyperlinkEnd(line: line, column: column, target: target)
                } else {
                    // the link's own cells, not the word's: `a.example,b.example` is two links
                    while last + 1 < Int32(cells.count), cells[Int(last) + 1] != 0, cells[Int(last) + 1] != 32,
                          self.link(line: line, column: last + 1)?.text == link.text { last += 1 }
                }
                let text = String(TerminalLink.row(Array(cells[Int(column)...Int(last)]), column: 0).text)
                // a link the row break carries on, from the end of one row to the start of the next, is one link
                if column == start, var previous = found.last, previous.target == link.text,
                   previous.line + previous.rows == line, previous.end == previousEnd {
                    previous.text += text
                    previous.rows += 1
                    previous.first = min(previous.first, column)
                    previous.last = max(previous.last, last)
                    previous.end = last
                    found[found.count - 1] = previous
                } else {
                    found.append(AccessLink(text: text, target: link.text, line: line, first: column, last: last, end: last))
                }
                column = last + 1
            }
        }
        return found
    }

    /// publishAccess gives the shim the panel's shown text, as its name, and its links.
    func publishAccess() {
        guard passive, let window else { return }
        let shown = (0..<lineCount).map { String(TerminalLink.row(runes(line: $0), column: 0).text).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
        let links = accessLinks()
        let cell = cellMetrics
        accessMetrics = cell
        let texts = links.map { Array($0.text.utf16) + [0] }, targets = links.map { Array($0.target.utf16) + [0] }
        var name = Array(shown.utf16) + [0]
        withPointers(texts) { textPointers in
            withPointers(targets) { targetPointers in
                var records = links.indices.map { index in
                    let link = links[index]
                    let top = cell.padding + link.line * cell.height
                    return nt_hud_link(text: textPointers[index], target: targetPointers[index],
                                       rect: (cell.padding + link.first * cell.width, top, cell.padding + (link.last + 1) * cell.width, top + link.rows * cell.height))
                }
                nt_hud_access_set(UnsafeMutableRawPointer(window), &name, &records, Int32(records.count))
            }
        }
    }

    /// accessStale is whether the cells changed size since the links were measured, which moves them with no new text.
    var accessStale: Bool {
        guard let measured = accessMetrics else { return false }
        let cell = cellMetrics
        return measured != cell
    }

    /// invokeAccessLink follows the link UI Automation invoked, as a Ctrl+click on it does; one the panel's text replaced
    /// before the invoke arrived opens nothing.
    func invokeAccessLink(_ index: Int32, generation: Int64) {
        guard let window else { return }
        let handle = UnsafeMutableRawPointer(window)
        let length = nt_hud_access_target(handle, generation, index, nil, 0)
        guard length > 0 else { return }
        var target = [UInt16](repeating: 0, count: Int(length))
        nt_hud_access_target(handle, generation, index, &target, length)
        onLink?(String(decoding: target, as: UTF16.self), false)
    }

    static func isRooted(_ path: String) -> Bool {
        let characters = Array(path.prefix(3))
        let drive = characters.count == 3 && characters[0].isLetter && characters[1] == ":" && "\\/".contains(characters[2])
        return drive || path.hasPrefix("/") || path.hasPrefix("~") || path.lowercased().hasPrefix("file://")
    }
}

/// withPointers lends `body` a pointer to each NUL-terminated buffer, all valid for the call.
private func withPointers<Result>(_ buffers: [[UInt16]], _ body: ([UnsafePointer<UInt16>?]) -> Result) -> Result {
    var pointers: [UnsafePointer<UInt16>?] = []
    func lend(_ index: Int) -> Result {
        guard index < buffers.count else { return body(pointers) }
        return buffers[index].withUnsafeBufferPointer { buffer in
            pointers.append(buffer.baseAddress)
            return lend(index + 1)
        }
    }
    return lend(0)
}
