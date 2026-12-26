import Foundation
import SwiftHighlight
import agtermCore

/// TextHighlight colors a text page's code as the Mac's native page does (`NativeTextTheme`, `NativeTextGrammars`):
/// SwiftHighlight's scopes on page.css's colors from the terminal theme, in UTF-16 runs a native page applies.
public enum TextHighlight {
    /// Run is one token's stretch of the text, its color as 0xRRGGBB, and whether it is italic.
    public struct Run: Equatable, Sendable {
        public let start: Int
        public let length: Int
        public let foreground: UInt32
        public let italic: Bool
    }

    /// runs highlights `code` in `language`, a highlight.js name as `TextPage.language(forFile:)` gives it, with the
    /// 16 colors of `palette` (`#rrggbb`, page.css's fallbacks where it gives none); nil for a language SwiftHighlight
    /// lacks and over `TextPage.maxHighlightBytes`, which the page shows plain as the WebView2 page does.
    public static func runs(_ code: String, language: String, palette: [String], foreground: UInt32, background: UInt32,
                            dark: Bool) -> [Run]? {
        guard code.utf8.count <= TextPage.maxHighlightBytes, let grammar = grammar(language) else { return nil }
        let theme = syntax(palette: palette, foreground: foreground, background: background, dark: dark)
        let tokens = grammar.tokenize(code, registry: registry)
        var runs: [Run] = []
        runs.reserveCapacity(tokens.count)
        // tokens count UTF-8 bytes in order; walk the text once to turn them into UTF-16 offsets
        var utf8 = 0, utf16 = 0
        var scalars = code.unicodeScalars.makeIterator()
        func advance(to byte: Int) {
            while utf8 < byte, let scalar = scalars.next() {
                utf8 += UTF8.width(scalar)
                utf16 += UTF16.width(scalar)
            }
        }
        for token in tokens where token.scope.id != 0 {
            advance(to: token.range.lowerBound)
            let start = utf16
            advance(to: token.range.upperBound)
            let style = theme.style(for: token.scope)
            let color = style.foreground
            let rgb = UInt32(color.red) << 16 | UInt32(color.green) << 8 | UInt32(color.blue)
            guard rgb != foreground || style.italic, utf16 > start else { continue }
            runs.append(Run(start: start, length: utf16 - start, foreground: color.alpha == 255 ? rgb : blend(color, over: background),
                            italic: style.italic))
        }
        return runs
    }

    // the names SwiftHighlight spells otherwise
    private static let names = ["bash": "shell", "less": "scss", "objectivec": "objective-c"]

    private static func grammar(_ name: String) -> Language? {
        guard let language = registry.language(named: names[name] ?? name), language.id != Language.plainText.id else { return nil }
        return language
    }

    // page.css's fallbacks, where the theme leaves a slot empty
    private static let fallbacks: [Int: UInt32] = [1: 0xC8463C, 2: 0x5FB36A, 4: 0x3D7FD9, 5: 0xB67AD8, 6: 0x3FB5C0,
                                                   9: 0xE07A6E, 11: 0xD9B45A, 12: 0x6CA0DC]

    // the scopes SwiftHighlight's grammars emit, mapped onto the highlight.js classes page.css colors
    private static func syntax(palette: [String], foreground: UInt32, background: UInt32, dark: Bool) -> Theme {
        func color(_ index: Int) -> ThemeColor {
            (palette.count == 16 ? ThemeColor(hex: palette[index]) : nil) ?? ThemeColor(rgb: fallbacks[index] ?? 0)
        }
        let text = ThemeColor(rgb: foreground)
        var muted = text
        muted.alpha = 140
        let keyword = Style(color(5)), string = Style(color(2)), value = Style(color(6)), title = Style(color(4))
        let type = Style(color(11)), comment = Style(muted, italic: true)
        return Theme(name: "agterm", isDark: dark, foreground: text, background: ThemeColor(rgb: background), styles: [
            .keyword: keyword, .keywordDeclaration: keyword, .modifier: keyword,
            .string: string, .stringRegex: string, .character: string, .inserted: string,
            .number: value, .constant: value, .key: value, .tagAttribute: value, .property: value, .variable: value,
            .function: title, .functionCall: title, .functionBuiltin: title, .heading: title,
            .type: type, .typeBuiltin: type,
            .comment: comment, .quote: comment, .preprocessor: comment,
            .deleted: Style(color(1)),
        ])
    }

    private static func blend(_ color: ThemeColor, over background: UInt32) -> UInt32 {
        let share = Double(color.alpha) / 255
        func channel(_ front: UInt8, _ shift: UInt32) -> UInt32 {
            let back = Double((background >> shift) & 0xFF)
            return UInt32((Double(front) * share + back * (1 - share)).rounded()) << shift
        }
        return channel(color.red, 16) | channel(color.green, 8) | channel(color.blue, 0)
    }

    /// registry is SwiftHighlight's languages with its YAML grammar corrected as the Mac corrects it: the library has
    /// no rule for `|` and `>` blocks and opens a string at any apostrophe.
    private static let registry: LanguageRegistry = {
        let registry = LanguageRegistry.shared
        if var yaml = registry.grammars.first(where: { $0.id == "yaml" }) {
            correct(&yaml)
            _ = try? registry.register(yaml)
        }
        return registry
    }()

    private static func correct(_ yaml: inout Grammar) {
        let header = #"([|>][-+\d]*)\s*(#.*)?$"#
        // a quote opens a string only where a value starts
        let valueStart = #"(?<=^[\s-]{0,32}|[\[{,:]\s{0,8})"#
        let rules = (yaml.states["root"]?.rules ?? []).map { rule in
            guard rule.push != nil, let match = rule.match else { return rule }
            var rule = rule
            rule.match = valueStart + match
            return rule
        }
        yaml.states["root"] = GrammarState(rules: [
            .push(#"^( *)([^\s#-][^#]*?)\s*(:)\s+"# + header, "block",
                  captures: [2: .key, 3: .punctuation, 4: .keywordOperator, 5: .commentLine], delimiter: 1),
            .push(#"^( *)(-) ([^\s#][^#]*?)\s*(:)\s+"# + header, "itemBlock",
                  captures: [2: .listMarker, 3: .key, 4: .punctuation, 5: .keywordOperator, 6: .commentLine], delimiter: 1),
            .push(#"^( *)(-)\s+"# + header, "block",
                  captures: [2: .listMarker, 3: .keywordOperator, 4: .commentLine], delimiter: 1)
        ] + rules)
        // a block lasts while its lines are indented past its key, which in a list item starts two columns in
        yaml.states["block"] = GrammarState(rules: [.pop(#"^(?!\k |\s*$)"#)])
        yaml.states["itemBlock"] = GrammarState(rules: [.pop(#"^(?!\k   |\s*$)"#)])
    }
}
