/// TerminalLink finds the web address or path under a click in a terminal row. Only http and https go to the shell: a
/// file or other scheme handed to it could run a program, so a path only ever opens as a page or is revealed.
public enum TerminalLink {
    /// row turns a row's cells into text: `runes` holds one value a cell, 0 for a blank cell and `wideTail` for the
    /// second cell of a wide character. It gives the text and the character index of cell `column`.
    public static let wideTail = UInt32.max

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

    /// url is the address whose characters include `index`, with `www.` given https and closing punctuation trimmed.
    public static func url(in text: [Character], at index: Int) -> String? {
        guard text.indices.contains(index), !separates(text[index]) else { return nil }
        var start = index, end = index
        while start > 0, !separates(text[start - 1]) { start -= 1 }
        while end + 1 < text.count, !separates(text[end + 1]) { end += 1 }
        var word = String(text[start...end])
        guard let scheme = ["https://", "http://", "www."].first(where: { word.lowercased().contains($0) }),
              let found = word.lowercased().range(of: scheme) else { return nil }
        let offset = word.distance(from: word.startIndex, to: found.lowerBound)
        guard start + offset <= index else { return nil }
        word = String(word.dropFirst(offset))
        while let last = word.last, ".,;:!?'\"".contains(last) || closesUnopened(last, in: word) { word.removeLast() }
        guard word.count > scheme.count, start + offset + word.count > index else { return nil }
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
