/// TerminalLink finds the web address or path under a click in a terminal row. Only http and https go to the shell: a
/// file or other scheme handed to it could run a program, so a path only ever opens as a page or is revealed.
public enum TerminalLink {
    /// row turns a row's cells into text: `runes` holds one value a cell, 0 for a blank cell and `wideTail` for the
    /// second cell of a wide character. It gives the text and the character index of cell `column`.
    public static let wideTail = UInt32.max
    /// cut is the `…` a HUD ends a row it cut with.
    public static let cut = UInt32(0x2026)

    /// clipped is whether the word holding character `index` runs into a `…`, so a HUD cut it and does not show it whole.
    public static func clipped(_ text: [Character], at index: Int) -> Bool {
        guard text.indices.contains(index) else { return false }
        var start = index, end = index
        while start > 0, !text[start - 1].isWhitespace { start -= 1 }
        while end + 1 < text.count, !text[end + 1].isWhitespace { end += 1 }
        return text[start...end].contains("\u{2026}")
    }

    public static func row(_ runes: [UInt32], column: Int) -> (text: [Character], index: Int) {
        var text: [Character] = []
        var index = 0
        for (cell, rune) in runes.enumerated() {
            if rune == wideTail {
                continue
            }
            if cell <= column { index = text.count }
            text.append(Character(Unicode.Scalar(rune).flatMap { $0 == "\0" ? nil : $0 } ?? " "))
        }
        return (text, index)
    }

    /// Line is one buffer row: its cells as `row` reads them, and whether the terminal wrapped it onto the next.
    public struct Line {
        public var runes: [UInt32]
        public var wrapped: Bool
        public init(runes: [UInt32], wrapped: Bool) {
            self.runes = runes
            self.wrapped = wrapped
        }
    }

    /// logical is the text of the line holding cell `column` of buffer line `at`, joined with the rows it runs over:
    /// one the terminal wrapped, and one a program broke at the right edge (within `margin` cells) before a row that
    /// starts indented, its indent dropped, as Claude Code breaks a long address. An indent may end in a quote gutter
    /// (`▎`) the broken row also starts with. `line` gives nil past the buffer.
    public static func logical(at: Int, column: Int, margin: Int = 3, span: Int = 8,
                               line: (Int) -> Line?) -> (text: [Character], index: Int) {
        guard let here = line(at) else { return ([], -1) }
        func blanks(_ runes: [UInt32], from start: Int) -> Int { runes.dropFirst(start).prefix { $0 == 0 || $0 == 32 }.count }
        /// joins is the number of leading cells `next` drops to continue `row`, nil when it starts a line of its own
        func joins(_ row: Line, _ next: Line) -> Int? {
            if row.wrapped { return 0 }
            guard let last = row.runes.lastIndex(where: { $0 != 0 && $0 != 32 }), last >= row.runes.count - 1 - margin else { return nil }
            var skip = blanks(next.runes, from: 0)
            if skip < next.runes.count, gutters.contains(next.runes[skip]), row.runes.prefix(skip + 1) == next.runes.prefix(skip + 1) {
                skip += 1 + blanks(next.runes, from: skip + 1)
            }
            return skip > 0 && skip < next.runes.count ? skip : nil
        }
        var rows = [(runes: here.runes, skip: 0)]
        var first = at, current = here
        while first > at - span, let previous = line(first - 1), let skip = joins(previous, current) {
            rows[0].skip = skip
            rows.insert((previous.runes, 0), at: 0)
            first -= 1
            current = previous
        }
        current = here
        var last = at
        while last < at + span, let next = line(last + 1), let skip = joins(current, next) {
            rows.append((next.runes, skip))
            last += 1
            current = next
        }
        var text: [Character] = []
        var index = -1
        for (offset, row) in rows.enumerated() {
            let cells = Array(row.runes.dropFirst(row.skip))
            let isHere = first + offset == at
            let part = self.row(cells, column: isHere ? column - row.skip : 0)
            if isHere { index = column < row.skip ? -1 : text.count + part.index }
            // a row's trailing blanks end it unless the terminal wrapped it
            var piece = part.text
            if offset + 1 < rows.count, rows[offset + 1].skip > 0 { while piece.last == " " { piece.removeLast() } }
            text += piece
        }
        return (text, index)
    }

    /// url is the address whose characters include `index`, a web or `ssh://` one (#909), with `www.` given https and closing
    /// punctuation trimmed.
    public static func url(in text: [Character], at index: Int) -> String? {
        guard text.indices.contains(index), !separates(text[index]) else { return nil }
        var start = index, end = index
        while start > 0, !separates(text[start - 1]) { start -= 1 }
        while end + 1 < text.count, !separates(text[end + 1]) { end += 1 }
        var word = String(text[start...end])
        guard let scheme = ["https://", "http://", "ssh://", "www."].first(where: { word.lowercased().contains($0) }),
              let found = word.lowercased().range(of: scheme) else { return nil }
        let offset = word.distance(from: word.startIndex, to: found.lowerBound)
        guard start + offset <= index else { return nil }
        word = String(word.dropFirst(offset))
        while let last = word.last, ".,;:!?'\"".contains(last) || closesUnopened(last, in: word) { word.removeLast() }
        guard word.count > scheme.count, start + offset + word.count > index else { return nil }
        // an ssh address is a link only when agterm can open it (a `git+ssh://…/repo.git` remote is not)
        if scheme == "ssh://", SshLink.parse(word) == nil { return nil }
        return scheme == "www." ? "https://" + word : word
    }

    /// path is the path-shaped word whose characters include `index`: a drive, home, rooted, dot-relative or `file://`
    /// spelling, or any word with a separator, which core's `LinkPolicy.locations` then checks against the disk. A UNC
    /// path and another scheme are none, as core refuses them.
    public static func path(in text: [Character], at index: Int) -> String? {
        guard text.indices.contains(index), !separatesPath(text[index]) else { return nil }
        var start = index, end = index
        while start > 0, !separatesPath(text[start - 1]) { start -= 1 }
        while end + 1 < text.count, !separatesPath(text[end + 1]) { end += 1 }
        var word = String(text[start...end])
        while let first = word.first, "([".contains(first) { word.removeFirst() }
        while let last = word.last, closesUnopened(last, in: word) { word.removeLast() }
        let lower = word.lowercased()
        if lower.hasPrefix("file://") { return word }
        guard !word.contains("://"), !word.hasPrefix("\\\\"), !word.hasPrefix("//"),
              word.contains("/") || word.contains("\\") else { return nil }
        return word
    }

    /// portable is `raw` in the spelling core's `LinkPolicy` reads: a drive path as Foundation's own `/C:/…` and every
    /// backslash a slash; a link with a scheme is unchanged.
    public static func portable(_ raw: String) -> String {
        guard !raw.contains("://"), !raw.lowercased().hasPrefix("file:") else { return raw }
        let path = raw.replacingOccurrences(of: "\\", with: "/")
        return isDrivePath(path) ? "/" + path : path
    }

    /// native is a path core gave back, `/C:/…` included, in Windows' own spelling.
    public static func native(_ path: String) -> String {
        let trimmed = path.hasPrefix("/") && isDrivePath(String(path.dropFirst())) ? String(path.dropFirst()) : path
        return trimmed.replacingOccurrences(of: "/", with: "\\")
    }

    private static func isDrivePath(_ path: String) -> Bool {
        let characters = Array(path.prefix(3))
        return characters.count == 3 && characters[0].isASCII && characters[0].isLetter && characters[1] == ":" && characters[2] == "/"
    }

    /// gutters are the bars a TUI draws down a quote's left edge
    private static let gutters: Set<UInt32> = [0x2502, 0x2503, 0x258C, 0x258D, 0x258E, 0x258F]

    private static func separatesPath(_ character: Character) -> Bool {
        character.isWhitespace || "<>\"'`{}|^*?".contains(character)
    }

    private static func separates(_ character: Character) -> Bool {
        character.isWhitespace || "<>\"`{}|\\^".contains(character)
    }

    private static func closesUnopened(_ character: Character, in word: String) -> Bool {
        let pairs: [Character: Character] = [")": "(", "]": "["]
        guard let opening = pairs[character] else { return false }
        return word.filter { $0 == character }.count > word.filter { $0 == opening }.count
    }
}
