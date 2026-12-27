import Foundation
import Markdown
import agtermCore

/// MarkdownRTF lays a markdown page out as the RTF the native page loads into RichEdit (#862 step 2), with page.css's
/// look: render.js's rules (frontmatter, task boxes, the links that stay links, alt text for a picture left out) on
/// swift-markdown's parse.
///
/// Lengths are written at twice their size, so 15px text is a whole `\fs45`; the page's zoom halves them back.
/// A picture is U+E000 (RichEdit drops a U+FFFC with no object behind it) in a paragraph of its own spacing, which the page replaces with the picture it is given.
public enum MarkdownRTF {
    /// unit is how much larger than page.css the RTF is written: the page zooms by `1 / unit`.
    public static let unit = 2

    public struct Heading: Equatable, Sendable {
        public let level: Int
        public let title: String
        public let slug: String
    }

    public struct Document: Equatable, Sendable {
        public let rtf: String
        public let headings: [Heading]
        /// images are the picture each U+E000 shows, in document order: an index into the page's embedded pictures.
        public let images: [Int]
        /// alts are those pictures' alt texts, their names in UI Automation.
        public let alts: [String]
        /// links are the addresses of the document's links, in order: the page reports a click by its place here.
        public let links: [String]
        /// width is the table and picture width the document was laid out for, in CSS pixels.
        public let width: Double
    }

    /// Colors are page.css's variables in a theme's colors.
    public struct Colors: Equatable, Sendable {
        let foreground, muted, rule, tint, accent, heading, code, link: UInt32
        let palette: [String]
        let background: UInt32
        let dark: Bool

        public init(theme: HtmlOverlayTheme) {
            func hex(_ value: String?, _ fallback: UInt32) -> UInt32 { value.flatMap { UInt32($0.dropFirst(), radix: 16) } ?? fallback }
            let palette = theme.palette.count == 16 ? theme.palette : []
            let foreground = hex(theme.foreground, 0xD4D4D4), background = hex(theme.background, 0x1E1E1E)
            func slot(_ index: Int, _ fallback: UInt32) -> UInt32 { palette.isEmpty ? fallback : hex(palette[index], fallback) }
            self.foreground = foreground
            self.background = background
            self.palette = palette
            dark = theme.dark
            muted = Self.mix(foreground, background, 0.55)
            rule = Self.mix(foreground, background, 0.13)
            tint = Self.mix(foreground, background, 0.05)
            accent = slot(4, 0x3D7FD9)
            heading = slot(12, 0x6AA4F0)
            code = Self.mix(slot(9, 0xE07A6E), foreground, 0.75)
            link = slot(6, 0x3FB5C0)
        }

        /// decor is what the page draws round paragraphs: the rule, accent and tint colors
        public var decor: [UInt32] { [rule, accent, tint] }

        /// mix is `share` of `front` over `back`, as CSS's color-mix over the page's background.
        static func mix(_ front: UInt32, _ back: UInt32, _ share: Double) -> UInt32 {
            var mixed: UInt32 = 0
            for shift in [16, 8, 0] as [UInt32] {
                let one = Double((front >> shift) & 0xFF), two = Double((back >> shift) & 0xFF)
                mixed |= UInt32((one * share + two * (1 - share)).rounded()) << shift
            }
            return mixed
        }
    }

    /// document lays `markdown` out for a text column `width` CSS pixels wide; `images` maps a picture reference as
    /// written, percent-decoded, to the embedded picture it shows, and `sizes` gives each embedded picture's pixels.
    public static func document(_ markdown: String, colors: Colors, mono: String, width: Double,
                                images: [String: Int] = [:], sizes: [Int: (width: Int, height: Int)] = [:]) -> Document {
        var writer = Writer(colors: colors, mono: mono, width: max(width, 120), images: images, sizes: sizes)
        // a U+E000 of the file's own would take a picture's place
        let (yaml, body) = MarkdownPage.frontmatter(markdown.replacingOccurrences(of: "\u{E000}", with: "\u{FFFD}"))
        if let yaml { writer.code(yaml, language: "yaml", wrap: true, indent: 0) }
        for block in Markdown.Document(parsing: body, options: [.disableSmartOpts]).children { writer.block(block, context: .top) }
        let titles = writer.headings.map(\.title)
        let slugs = MarkdownLink.slugs(titles)
        let headings = zip(writer.headings, slugs).map { Heading(level: $0.level, title: $0.title, slug: $1) }
        return Document(rtf: writer.finish(), headings: headings, images: writer.pictures, alts: writer.alts, links: writer.links,
                        width: max(width, 120))
    }

    /// Context is where a block sits: its list and quote nesting, which set its indent and color.
    struct Context {
        var indent = 0.0
        var quote = 0
        var tight = false
        /// item is true inside a list item: a list there opens 0.3em below, as page.css's `li > ul`
        var item = false
        static let top = Context()
    }

    struct Writer {
        let colors: Colors
        let mono: String
        let width: Double
        let images: [String: Int]
        let sizes: [Int: (width: Int, height: Int)]
        var body = ""
        var colorIndex: [UInt32: Int] = [:]
        var colorOrder: [UInt32] = []
        var headings: [(level: Int, title: String)] = []
        /// mark is the open paragraph's, from paragraphHead
        var mark: Mark?
        var pictures: [Int] = []
        var alts: [String] = []
        var links: [String] = []
        /// below is the bottom margin the last block left, which the next block's top margin collapses into
        var below = 0.0
        var first = true

        init(colors: Colors, mono: String, width: Double, images: [String: Int], sizes: [Int: (width: Int, height: Int)]) {
            self.colors = colors
            self.mono = mono
            self.width = width
            self.images = images
            self.sizes = sizes
        }

        mutating func color(_ value: UInt32) -> Int {
            if let known = colorIndex[value] { return known }
            colorOrder.append(value)
            colorIndex[value] = colorOrder.count
            return colorOrder.count
        }

        func twips(_ pixels: Double) -> Int { Int((pixels * 15 * Double(unit)).rounded()) }
        func size(_ pixels: Double) -> Int { Int((pixels * 1.5 * Double(unit)).rounded()) }

        /// margin is the space before a block whose top margin is `top`, collapsed with the last block's bottom one, which
        /// no paragraph writes as its own space after.
        mutating func margin(top: Double, bottom: Double) -> Int {
            // page.css's 20px top padding stands before the first block, where it scrolls with the text
            let before = first ? 20 : max(top, below)
            first = false
            below = bottom
            return twips(before)
        }

        func finish() -> String {
            var table = "{\\colortbl;"
            for value in colorOrder { table += "\\red\(value >> 16 & 0xFF)\\green\(value >> 8 & 0xFF)\\blue\(value & 0xFF);" }
            table += "}"
            return "{\\rtf1\\ansi\\ansicpg1252\\uc1\\deff0{\\fonttbl{\\f0\\fswiss Arial;}{\\f1\\fmodern \(escape(mono));}}" + table
                + "\\viewkind4\\pard\\f0" + body + "\\pard\\sb\(twips(40))\\sa0\\fs2\\par}"
        }

        // MARK: blocks

        mutating func block(_ markup: any Markup, context: Context) {
            switch markup {
            case let heading as Markdown.Heading: self.heading(heading, context: context)
            case let paragraph as Paragraph: self.paragraph(paragraph.children, context: context)
            case let list as UnorderedList: self.list(Array(list.listItems), ordered: nil, context: context)
            case let list as OrderedList: self.list(Array(list.listItems), ordered: Int(list.startIndex), context: context)
            case let quote as BlockQuote:
                var inner = context
                inner.indent += 18
                inner.quote += 1
                for child in quote.children { block(child, context: inner) }
            case let code as CodeBlock:
                self.code(code.code.hasSuffix("\n") ? String(code.code.dropLast()) : code.code, language: code.language,
                          wrap: false, indent: context.indent)
            case is ThematicBreak:
                let space = margin(top: 24, bottom: 24)
                if space > 0 { body += "\\pard\\sb0\\sa0\\sl-\(space)\\slmult0\\fs2\\par" }
                body += "\\pard\\li\(twips(context.indent))\\sb0\\sa0\\sl-\(twips(1))\\slmult0\\fs2" + end(.line)
            case let table as Markdown.Table: self.table(table, context: context)
            case let html as HTMLBlock:
                // render.js's markdown-it runs with html off: the block shows as its text
                let text = html.rawHTML.hasSuffix("\n") ? String(html.rawHTML.dropLast()) : html.rawHTML
                plain(text, context: context)
            default:
                for child in markup.children { block(child, context: context) }
            }
        }

        /// rule is a cell border `pixels` wide: RichEdit draws a cell's borders but none of a paragraph's.
        mutating func rule(_ pixels: Double, _ value: UInt32) -> String {
            "\\brdrs\\brdrw\(twips(pixels))\\brdrcf\(color(value))"
        }

        /// Mark says what the page draws round a paragraph and RichEdit does not: the spacing in twips of its paragraph
        /// mark, which RichEdit keeps and shows nowhere (inline code's one twip is the same kind of mark). A table would
        /// draw them, but a screen reader announces every one as a table.
        /// A heading's mark is 5 plus its level: the page gives it the heading style UI Automation reports, and rules h1 and h2.
        enum Mark: Int { case quote = 3, line, code, h1, h2, h3, h4, h5, h6 }

        /// end closes a paragraph, its mark carrying `mark`
        func end(_ mark: Mark?) -> String { mark.map { "{\\expndtw\($0.rawValue)\\par}" } ?? "\\par" }

        /// paragraphHead opens a paragraph, a heading's of `level`, `under` a ruled heading's gap to its rule.
        mutating func paragraphHead(top: Double, bottom: Double, context: Context, lineHeight: Double?, under: Double? = nil,
                                    level: Int? = nil, picture: Bool = false) {
            var space = margin(top: context.tight ? 0 : top, bottom: context.tight ? 0 : bottom)
            // RichEdit draws a picture taller than the line over its paragraph's space before: the space goes before it
            if picture, space > 0 {
                body += "\\pard\\sb0\\sa0\\sl-\(space)\\slmult0\\fs2\\par"
                space = 0
            }
            body += "\\pard\\li\(twips(context.indent))\\fi0\\sb\(space)\\sa\(twips(under ?? 0))"
            mark = level.flatMap { Mark(rawValue: 5 + $0) } ?? (context.quote > 0 ? .quote : nil)
            if let lineHeight { body += "\\sl\(twips(lineHeight))\\slmult0" }
        }

        mutating func paragraphEnd() {
            body += end(mark)
            mark = nil
        }

        mutating func heading(_ heading: Markdown.Heading, context: Context) {
            let sizes: [Double] = [25.5, 20.25, 17.25, 15, 15, 15]
            let level = min(max(heading.level, 1), 6)
            let pixels = sizes[level - 1]
            let top = level == 1 ? 0.4 * pixels : 1.6 * pixels
            let ruled = level <= 2
            let pad = level == 1 ? 0.25 * pixels : 0.2 * pixels
            paragraphHead(top: top, bottom: 0.6 * pixels, context: context, lineHeight: 1.3 * pixels, under: ruled ? pad : nil,
                          level: level)
            body += "\\f0\\fs\(size(pixels))\\b\\cf\(color(colors.heading)) "
            headings.append((level, heading.plainText.trimmingCharacters(in: .whitespacesAndNewlines)))
            var style = Style(pixels: pixels, color: colors.heading, bold: true)
            inlines(heading.children, style: &style)
            body += "\\b0"
            paragraphEnd()
        }

        mutating func paragraph(_ children: MarkupChildren, context: Context, lead: String = "") {
            let items = Array(children)
            let picture = items.contains(where: holdsPicture)
            // a picture's paragraph keeps single spacing: an exact line height cuts the picture to it
            paragraphHead(top: 13.5, bottom: 13.5, context: context, lineHeight: picture ? nil : 24, picture: picture)
            body += lead.isEmpty ? "" : lead
            let foreground = context.quote > 0 ? colors.muted : colors.foreground
            body += "\\f0\\fs\(size(15))\\cf\(color(foreground)) "
            var style = Style(pixels: 15, color: foreground)
            for item in items { inline(item, style: &style) }
            paragraphEnd()
        }

        mutating func plain(_ text: String, context: Context) {
            paragraphHead(top: 13.5, bottom: 13.5, context: context, lineHeight: 24)
            body += "\\f0\\fs\(size(15))\\cf\(color(context.quote > 0 ? colors.muted : colors.foreground)) "
            body += escape(text).replacingOccurrences(of: "\n", with: "\\line ")
            paragraphEnd()
        }

        mutating func list(_ items: [ListItem], ordered start: Int?, context: Context) {
            let depth = Int((context.indent / 30).rounded())
            let bullets = ["\u{2022}", "\u{25E6}", "\u{25AA}"]
            let tight = items.allSatisfy { item in item.children.filter { $0 is Paragraph }.count <= 1 }
                && !items.isEmpty && isTight(items)
            var first = true
            for (index, item) in items.enumerated() {
                var inner = context
                inner.indent += 30
                inner.tight = false
                inner.item = true
                var marker = start.map { "\($0 + index)." } ?? bullets[min(depth, 2)]
                var markerColor = colors.muted
                var children = Array(item.children)
                if let box = item.checkbox, children.first is Paragraph {
                    marker = box == .checked ? "\u{2611}" : "\u{2610}"
                    // render.js's checkbox is disabled, which draws it grey whatever accent-color says
                    markerColor = colors.muted
                }
                let lead = "\\fi-\(twips(22))\\tx\(twips(inner.indent))\\f0\\fs\(size(15))\\cf\(color(markerColor)) \(escape(marker))\\tab "
                let gap: Double = first && !context.item ? 13.5 : 4.5
                if let paragraph = children.first as? Paragraph {
                    children.removeFirst()
                    var head = inner
                    head.tight = true
                    let space = margin(top: gap, bottom: tight ? 0 : 13.5)
                    let items = Array(paragraph.children)
                    let picture = items.contains(where: holdsPicture)
                    body += "\\pard\\li\(twips(inner.indent))\\sb\(space)\\sa0"
                    if !picture { body += "\\sl\(twips(24))\\slmult0" }
                    body += lead
                    let foreground = context.quote > 0 ? colors.muted : colors.foreground
                    body += "\\cf\(color(foreground)) "
                    var style = Style(pixels: 15, color: foreground)
                    for child in items { inline(child, style: &style) }
                    body += "\\par"
                    if tight { below = 0 }
                } else {
                    let space = margin(top: gap, bottom: 0)
                    body += "\\pard\\li\(twips(inner.indent))\\sb\(space)\\sa0\\sl\(twips(24))\\slmult0" + lead + "\\par"
                }
                for child in children {
                    var nested = inner
                    nested.tight = tight && child is Paragraph
                    if child is UnorderedList || child is OrderedList { below = max(below, 4.5) }
                    block(child, context: nested)
                }
                first = false
            }
            below = max(below, context.indent > 0 ? 4.5 : 13.5)
        }

        /// isTight follows CommonMark: no blank line between items or their blocks, which the source lines show.
        func isTight(_ items: [ListItem]) -> Bool {
            var last: Int?
            for item in items {
                guard let range = item.range else { continue }
                if let last, range.lowerBound.line > last + 1 { return false }
                var end = range.lowerBound.line
                var previous: Int?
                for child in item.children {
                    guard let child = child.range else { continue }
                    if let previous, child.lowerBound.line > previous + 1, !(item.child(at: 0) is Paragraph && previous == range.lowerBound.line - 1) {
                        return false
                    }
                    previous = child.upperBound.line
                    end = max(end, child.upperBound.line)
                }
                last = end
            }
            return true
        }

        mutating func code(_ code: String, language: String?, wrap: Bool, indent: Double) {
            let space = margin(top: 13.5, bottom: 13.5)
            let lines = code.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if space > 0 { body += "\\pard\\sb0\\sa0\\sl-\(space)\\slmult0\\fs2\\par" }
            var runs: [TextHighlight.Run] = []
            if let language = language?.split(separator: " ").first.map(String.init), !language.isEmpty {
                runs = TextHighlight.runs(code, language: language.lowercased(), palette: colors.palette, foreground: colors.foreground,
                                          background: colors.tint, dark: colors.dark) ?? []
            }
            let units = Array(code.utf16)
            var run = 0
            var offset = 0
            for (index, line) in lines.enumerated() {
                let length = line.utf16.count
                body += "\\pard\\li\(twips(indent + 14))\\ri\(twips(14))\\fi0\\sb\(index == 0 ? twips(10) : 0)"
                    + "\\sa\(index == lines.count - 1 ? twips(10) : 0)"
                body += "\\sl\(twips(19.575))\\slmult0\\f1\\fs\(size(13.5))\\cf\(color(colors.foreground)) "
                var at = offset
                let end = offset + length
                while at < end {
                    while run < runs.count, runs[run].start + runs[run].length <= at { run += 1 }
                    if run < runs.count, runs[run].start <= at {
                        let stop = min(end, runs[run].start + runs[run].length)
                        body += "{\\cf\(color(runs[run].foreground))\(runs[run].italic ? "\\i" : "") "
                            + escape(String(decoding: units[at..<stop], as: UTF16.self)) + "}"
                        at = stop
                    } else {
                        let next = run < runs.count ? min(end, runs[run].start) : end
                        body += escape(String(decoding: units[at..<next], as: UTF16.self))
                        at = next
                    }
                }
                offset = end + 1
                body += self.end(.code)
            }
            _ = wrap
        }

        mutating func table(_ table: Markdown.Table, context: Context) {
            let space = margin(top: 13.5, bottom: 13.5)
            if space > 0 { body += "\\pard\\sb0\\sa0\\sl-\(space)\\slmult0\\fs2\\par" }
            var rows: [(cells: [Markdown.Table.Cell], head: Bool)] = [(Array(table.head.cells), true)]
            for row in table.body.rows { rows.append((Array(row.cells), false)) }
            let columns = max(table.maxColumnCount, 1)
            let alignments = table.columnAlignments
            let widths = Self.widths(rows.map { row in row.cells.map { measure($0, bold: row.head) } }, columns: columns,
                                     room: max(width - context.indent, 60), padding: 24)
            for row in rows {
                // an empty head (`| | |`) is as tall as page.css's padding: a th with nothing in it has no line
                let empty = row.head && row.cells.allSatisfy { $0.plainText.trimmingCharacters(in: .whitespaces).isEmpty }
                // page.css's 12px each side: RichEdit drew a cell's text 4px off its line with `\trgaph` alone and 5px with the
                // padding words too (md-final runs), so the cell's paragraph indents make up the rest
                let pad = twips(12)
                body += "\\trowd\\trgaph\(pad)\\trpaddl\(pad)\\trpaddr\(pad)\\trpaddfl3\\trpaddfr3\\trleft\(twips(context.indent))"
                var right = context.indent
                for column in 0..<columns {
                    right += widths[column]
                    let border = "\\brdrs\\brdrw\(twips(1))\\brdrcf\(color(colors.rule))"
                    body += "\\clbrdrt\(border)\\clbrdrl\(border)\\clbrdrb\(border)\\clbrdrr\(border)"
                    body += "\\clpadl\(pad)\\clpadr\(pad)\\clpadfl3\\clpadfr3"
                    if row.head { body += "\\clcbpat\(color(colors.tint))" }
                    body += "\\cellx\(twips(right))"
                }
                for column in 0..<columns {
                    let align = switch column < alignments.count ? alignments[column] : nil {
                    case .center?: "\\qc"
                    case .right?: "\\qr"
                    default: "\\ql"
                    }
                    body += "\\pard\\intbl\(align)\\li\(twips(7))\\ri\(twips(7))\\sb\(twips(5))\\sa\(twips(5))\\sl\(empty ? "-\(twips(1))" : "\(twips(24))")\\slmult0\\f0"
                        + "\\fs\(empty ? 2 : size(15))"
                        + "\\cf\(color(colors.foreground))\(row.head ? "\\b" : "") "
                    if column < row.cells.count {
                        var style = Style(pixels: 15, color: colors.foreground, bold: row.head)
                        inlines(row.cells[column].children, style: &style)
                    }
                    body += "\(row.head ? "\\b0" : "")\\cell"
                }
                body += "\\row"
            }
            body += "\\pard"
        }

        /// Cell is a cell's width wanted on one line and the widest piece it cannot break, in CSS pixels.
        struct Cell { var preferred: Double; var minimum: Double }

        func measure(_ cell: Markdown.Table.Cell, bold: Bool) -> Cell {
            var preferred = 0.0, minimum = 0.0, word = 0.0
            func add(_ text: String, mono: Bool) {
                for scalar in text.unicodeScalars {
                    let step = Self.advance(scalar, mono: mono) * (bold ? 1.07 : 1)
                    preferred += step
                    if scalar == " " || scalar == "\t" {
                        minimum = max(minimum, word)
                        word = 0
                    } else {
                        word += step
                        // a path or a name breaks only after these, never inside a word
                        if "/\\-_.".unicodeScalars.contains(scalar) {
                            minimum = max(minimum, word)
                            word = 0
                        }
                    }
                }
            }
            func picture(_ image: Markdown.Image) {
                // a picture is as wide as it is, up to the column; one left out is its alt text
                if let index = imageIndex(image) {
                    let wide = Double(sizes[index]?.width ?? 120)
                    minimum = max(minimum, min(wide, width / 2))
                    preferred += min(wide, width)
                } else {
                    add("[image: \(image.plainText.isEmpty ? image.source ?? "" : image.plainText)]", mono: false)
                }
            }
            for inline in cell.children { Self.walk(inline, add, picture) }
            minimum = max(minimum, word)
            return Cell(preferred: preferred, minimum: minimum)
        }

        static func walk(_ markup: any Markup, _ add: (String, Bool) -> Void, _ picture: (Markdown.Image) -> Void) {
            switch markup {
            case let image as Markdown.Image: picture(image)
            case let text as Markdown.Text: add(text.string, false)
            case let code as InlineCode: add(code.code, true)
            case let html as InlineHTML: add(html.rawHTML, false)
            case is SoftBreak, is LineBreak: add(" ", false)
            default: for child in markup.children { walk(child, add, picture) }
            }
        }

        /// advance estimates a character's width at 15px: Arial's for text, a 13px mono cell for code.
        static func advance(_ scalar: Unicode.Scalar, mono: Bool) -> Double {
            if mono { return 13.05 * 0.6 }
            switch scalar {
            case "i", "l", "j", "I", ".", ",", ":", ";", "'", "|", "!", "f", "t", "r", " ": return 15 * 0.3
            case "m", "w", "M", "W": return 15 * 0.8
            case "A"..."Z": return 15 * 0.68
            case "0"..."9": return 15 * 0.556
            default: return scalar.properties.isEmojiPresentation || scalar.value > 0x2E80 ? 15 : 15 * 0.52
            }
        }

        /// widths fits the columns into `room` as a browser's automatic table does: each takes its widest unbreakable
        /// piece, and what is left goes to them in proportion to how much more they want; a table that cannot fit its
        /// minimums is as wide as they are, and the page scrolls (the user's choice A, #862).
        static func widths(_ rows: [[Cell]], columns: Int, room: Double, padding: Double) -> [Double] {
            var minimum = [Double](repeating: 0, count: columns), preferred = [Double](repeating: 0, count: columns)
            for row in rows {
                for (column, cell) in row.prefix(columns).enumerated() {
                    minimum[column] = max(minimum[column], cell.minimum + padding + 1)
                    preferred[column] = max(preferred[column], cell.preferred + padding + 1)
                }
            }
            for column in 0..<columns { minimum[column] = max(minimum[column], padding + 8) }
            let least = minimum.reduce(0, +), most = preferred.reduce(0, +)
            if most <= room { return preferred }
            if least >= room { return minimum }
            let extra = room - least, wanted = most - least
            return (0..<columns).map { minimum[$0] + extra * (preferred[$0] - minimum[$0]) / max(wanted, 1) }
        }

        // MARK: inlines

        struct Style {
            var pixels: Double
            var color: UInt32
            var bold = false
        }

        mutating func inlines(_ children: MarkupChildren, style: inout Style) {
            for child in children { inline(child, style: &style) }
        }

        mutating func inline(_ markup: any Markup, style: inout Style) {
            switch markup {
            case let text as Markdown.Text: body += escape(text.string)
            case is SoftBreak: body += " "
            case is LineBreak: body += "\\line "
            case let html as InlineHTML: body += escape(html.rawHTML)
            case let strong as Strong:
                body += "{\\b "
                inlines(strong.children, style: &style)
                body += "}"
            case let emphasis as Emphasis:
                body += "{\\i "
                inlines(emphasis.children, style: &style)
                body += "}"
            case let strike as Strikethrough:
                body += "{\\strike "
                inlines(strike.children, style: &style)
                body += "}"
            case let code as InlineCode:
                // one twip of spacing marks the run, whose tint the page draws round the glyphs
                body += "{\\f1\\fs\(size(style.pixels * 0.87))\\cf\(color(colors.code))\\expndtw1 " + escape(code.code) + "}"
            case let link as Markdown.Link:
                let destination = link.destination ?? ""
                // render.js keeps a web link and a fragment; any other link is text
                if destination.lowercased().hasPrefix("https://") || destination.lowercased().hasPrefix("http://")
                    || (destination.hasPrefix("#") && !destination.dropFirst().contains("#")) {
                    // a HYPERLINK field is a Hyperlink in UI Automation, with Invoke; the page takes its underline off
                    links.append(destination)
                    body += "{\\field{\\*\\fldinst{HYPERLINK \"\(escape(destination.replacingOccurrences(of: "\"", with: "%22")))\"}}"
                        + "{\\fldrslt{\\cf\(color(colors.link)) "
                    inlines(link.children, style: &style)
                    body += "}}}"
                } else {
                    inlines(link.children, style: &style)
                }
            case let image as Markdown.Image:
                if let index = imageIndex(image) {
                    pictures.append(index)
                    alts.append(image.plainText)
                    body += "\\u-8192\\'3f"  // U+E000
                } else {
                    let alt = image.plainText.isEmpty ? (image.source ?? "") : image.plainText
                    body += "{\\i\\cf\(color(colors.muted)) [image: \(escape(alt))]}"
                }
            default:
                for child in markup.children { inline(child, style: &style) }
            }
        }

        /// holdsPicture: a picture inside a link or emphasis goes in too, and an exact line height would cut it.
        func holdsPicture(_ markup: Markup) -> Bool {
            if let image = markup as? Markdown.Image { return imageIndex(image) != nil }
            return markup.children.contains(where: holdsPicture)
        }

        func imageIndex(_ image: Markdown.Image) -> Int? {
            guard let source = image.source, pictures.count < MarkdownPage.maxImages else { return nil }
            return images[source.removingPercentEncoding ?? source] ?? images[source]
        }
    }

    /// escape writes `text` as RTF: its control characters escaped, anything past ASCII as `\u` with a `?` fallback.
    static func escape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf16.count)
        for unit in text.utf16 {
            switch unit {
            case 0x5C: out += "\\\\"
            case 0x7B: out += "\\{"
            case 0x7D: out += "\\}"
            case 0x09: out += "\\tab "
            case 0x0A, 0x0D: out += " "
            case 0x20..<0x7F: out.unicodeScalars.append(Unicode.Scalar(unit)!)
            case 0..<0x20: break
            default: out += "\\u\(Int16(bitPattern: unit))?"
            }
        }
        return out
    }
}
