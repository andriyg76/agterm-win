import Foundation

/// ReviewRenderClean takes out of a `--render` page everything that can reach another host by markup alone: WebView2 has
/// no rule list, and its request filter never sees a DNS prefetch or a preconnect, which the Mac's rule list refuses.
/// It runs on the page `ReviewHtml` stamped and keeps every line break, since the anchors name lines.
/// Only an `a`/`area` link to http(s) stays, for Ctrl+click, with DNS prefetch turned off for the page.
public enum ReviewRenderClean {
    public static func clean(_ html: String) -> String {
        var scan = Scan(source: Array(html.utf8))
        scan.run()
        return String(decoding: scan.out, as: UTF8.self)
    }

    static let prefetchOff = #"<meta http-equiv="x-dns-prefetch-control" content="off">"#

    private struct Scan {
        let source: [UInt8]
        var out: [UInt8] = []
        private var at = 0
        private var copied = 0
        private var foreign = 0

        private static let raw: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes", "noscript"]
        /// dropped names an attribute that loads, sends or runs something whatever its value.
        private static let dropped: Set<String> = [
            "ping", "action", "formaction", "srcset", "imagesrcset", "poster", "background", "lowsrc", "dynsrc", "longdesc",
            "codebase", "archive", "manifest", "srcdoc", "http-equiv", "content", "attributionsrc", "itemtype", "profile",
        ]
        /// addressed names an attribute that holds an address, kept only for a picture in the page or a place in it.
        private static let addressed: Set<String> = ["src", "href", "xlink:href", "data", "code", "icon", "cite", "classid", "usemap"]

        init(source: [UInt8]) { self.source = source }

        mutating func run() {
            insertPrefetchOff()
            while let start = source[at...].firstIndex(of: UInt8(ascii: "<")) {
                at = start
                step()
            }
            out.append(contentsOf: source[copied...])
        }

        /// insertPrefetchOff puts the meta after a doctype, since anything before one sends the page into quirks mode.
        private mutating func insertPrefetchOff() {
            var index = 0
            while index < source.count, Self.isSpace(source[index]) { index += 1 }
            if starts("<!doctype", at: index), let end = source[index...].firstIndex(of: UInt8(ascii: ">")) { index = end + 1 } else { index = 0 }
            out.append(contentsOf: source[..<index])
            out.append(contentsOf: Array(ReviewRenderClean.prefetchOff.utf8))
            copied = index
        }

        private mutating func step() {
            let next = at + 1 < source.count ? source[at + 1] : 0
            if Self.isLetter(next) { return startTag() }
            if next == UInt8(ascii: "/") {
                if at + 2 < source.count, Self.isLetter(source[at + 2]) {
                    let name = name(from: at + 2)
                    if ["svg", "math"].contains(name) { foreign = max(0, foreign - 1) }
                }
                return skip(past: ">")
            }
            if starts("<!--", at: at) { return skip(past: "-->") }
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") { return skip(past: ">") }
            at += 1
        }

        private mutating func startTag() {
            let name = name(from: at + 1)
            var index = at + 1 + name.utf8.count
            var closed = false
            while index < source.count {
                let byte = source[index]
                if byte == UInt8(ascii: ">") { closed = source[index - 1] == UInt8(ascii: "/"); index += 1; break }
                if byte == UInt8(ascii: "/") || Self.isSpace(byte) { index += 1; continue }
                guard let attribute = attribute(from: index) else { index = source.count; break }
                if !keeps(attribute, in: name) { blank(attribute.start..<attribute.end) }
                index = attribute.end
            }
            at = index
            if ["svg", "math"].contains(name), !closed { foreign += 1 }
            guard Self.raw.contains(name), foreign == 0 || ["style", "script"].contains(name) else { return }
            rawText(name)
        }

        /// rawText reads an element whose text is not markup: a style's sheet is cleaned and a script's text dropped.
        private mutating func rawText(_ name: String) {
            let close = Array("</\(name)".utf8)
            var stop = source.count
            var from = at
            while let found = source[from...].firstIndex(of: UInt8(ascii: "<")) {
                let after = found + close.count
                if after <= source.count, zip(source[found..<after], close).allSatisfy({ Self.lower($0) == $1 }),
                   after == source.count || Self.isSpace(source[after]) || [UInt8(ascii: "/"), UInt8(ascii: ">")].contains(source[after]) {
                    stop = found
                    break
                }
                from = found + 1
            }
            if name == "style" { replace(at..<stop, with: Self.cleanSheet(Array(source[at..<stop]))) }
            if name == "script" { blank(at..<stop) }
            at = stop
        }

        private struct Attribute {
            let start: Int
            let end: Int
            let name: String
            let value: [UInt8]?
            let valueRange: Range<Int>?
        }

        private func attribute(from start: Int) -> Attribute? {
            var index = start + 1
            while index < source.count, !Self.isSpace(source[index]), !Array("/>=".utf8).contains(source[index]) { index += 1 }
            let name = String(decoding: source[start..<index].map(Self.lower), as: UTF8.self)
            var value = index
            while value < source.count, Self.isSpace(source[value]) { value += 1 }
            guard value < source.count, source[value] == UInt8(ascii: "=") else { return Attribute(start: start, end: index, name: name, value: nil, valueRange: nil) }
            value += 1
            while value < source.count, Self.isSpace(source[value]) { value += 1 }
            guard value < source.count else { return nil }
            if source[value] == UInt8(ascii: "\"") || source[value] == UInt8(ascii: "'") {
                guard let quote = source[(value + 1)...].firstIndex(of: source[value]) else { return nil }
                return Attribute(start: start, end: quote + 1, name: name, value: Array(source[(value + 1)..<quote]), valueRange: (value + 1)..<quote)
            }
            var end = value
            while end < source.count, !Self.isSpace(source[end]), source[end] != UInt8(ascii: ">") { end += 1 }
            return Attribute(start: start, end: end, name: name, value: Array(source[value..<end]), valueRange: value..<end)
        }

        private mutating func keeps(_ attribute: Attribute, in element: String) -> Bool {
            let name = attribute.name
            if name.hasPrefix("on") || Self.dropped.contains(name) { return false }
            if name == "style", let value = attribute.value, let range = attribute.valueRange {
                replace(range, with: Self.cleanSheet(value))
                return true
            }
            guard Self.addressed.contains(name) || name.hasSuffix(":href") else { return true }
            let value = String(decoding: attribute.value ?? [], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if value.hasPrefix("#") { return name != "data" }
            if value.hasPrefix("data:") { return ["src", "href", "xlink:href"].contains(name) && element != "base" }
            let link = (element == "a" || element == "area") && name == "href"
            return link && (value.hasPrefix("https://") || value.hasPrefix("http://"))
        }

        /// cleanSheet turns every address in a style sheet into `none` and drops an `@import`; a sheet with an escape is
        /// dropped whole, since `\75 rl(` is `url(` to a browser.
        static func cleanSheet(_ sheet: [UInt8]) -> [UInt8] {
            if sheet.contains(UInt8(ascii: "\\")) { return sheet.filter { $0 == 0x0A } }
            var out: [UInt8] = []
            var index = 0
            let functions = ["url(", "image-set(", "-webkit-image-set(", "image(", "cross-fade(", "-webkit-cross-fade(", "src("]
            while index < sheet.count {
                if starts("@import", in: sheet, at: index) {
                    let end = (sheet[index...].firstIndex(of: UInt8(ascii: ";")).map { $0 + 1 }) ?? sheet.count
                    out.append(contentsOf: sheet[index..<end].filter { $0 == 0x0A })
                    index = end
                    continue
                }
                if let function = functions.first(where: { starts($0, in: sheet, at: index) && !isNameByte(sheet, before: index) }) {
                    let end = closing(sheet, from: index + function.utf8.count)
                    let inner = String(decoding: sheet[(index + function.utf8.count)..<max(index + function.utf8.count, end - 1)], as: UTF8.self)
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\"'")).lowercased()
                    if function == "url(", inner.hasPrefix("data:") || inner.hasPrefix("#") {
                        out.append(contentsOf: sheet[index..<end])
                    } else {
                        out.append(contentsOf: Array("none".utf8))
                        out.append(contentsOf: sheet[index..<end].filter { $0 == 0x0A })
                    }
                    index = end
                    continue
                }
                out.append(sheet[index])
                index += 1
            }
            return out
        }

        private static func closing(_ sheet: [UInt8], from start: Int) -> Int {
            var depth = 1, index = start, quote: UInt8?
            while index < sheet.count {
                let byte = sheet[index]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                } else if byte == UInt8(ascii: "(") {
                    depth += 1
                } else if byte == UInt8(ascii: ")") {
                    depth -= 1
                    if depth == 0 { return index + 1 }
                }
                index += 1
            }
            return sheet.count
        }

        private static func isNameByte(_ sheet: [UInt8], before index: Int) -> Bool {
            guard index > 0 else { return false }
            let byte = lower(sheet[index - 1])
            return isLetter(byte) || (0x30...0x39).contains(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
        }

        private static func starts(_ text: String, in bytes: [UInt8], at index: Int) -> Bool {
            let pattern = Array(text.utf8)
            guard index + pattern.count <= bytes.count else { return false }
            return zip(bytes[index..<(index + pattern.count)], pattern).allSatisfy { lower($0) == $1 }
        }

        private func starts(_ text: String, at index: Int) -> Bool { Self.starts(text, in: source, at: index) }

        private mutating func skip(past text: String) {
            var end = at
            while end < source.count, !starts(text, at: end) { end += 1 }
            at = min(source.count, end + text.utf8.count)
        }

        /// blank drops a part of the page and keeps its line breaks.
        private mutating func blank(_ range: Range<Int>) { replace(range, with: source[range].filter { $0 == 0x0A }) }

        private mutating func replace(_ range: Range<Int>, with bytes: [UInt8]) {
            out.append(contentsOf: source[copied..<range.lowerBound])
            out.append(contentsOf: bytes)
            copied = range.upperBound
        }

        private func name(from start: Int) -> String {
            var end = start
            while end < source.count, !Self.isSpace(source[end]), !Array("/>".utf8).contains(source[end]) { end += 1 }
            return String(decoding: source[start..<end].map(Self.lower), as: UTF8.self)
        }

        private static func isLetter(_ byte: UInt8) -> Bool { (0x61...0x7A).contains(lower(byte)) }
        private static func isSpace(_ byte: UInt8) -> Bool { [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(byte) }
        private static func lower(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 0x20 : byte }
    }
}
