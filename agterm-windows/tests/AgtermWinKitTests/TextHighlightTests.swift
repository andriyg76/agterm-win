import AgtermWinKit
import Foundation
import Testing

struct TextHighlightTests {
    // SwiftHighlight counts UTF-8 bytes and RichEdit UTF-16 units: past non-ASCII text a slip colors the wrong characters
    @Test func colorsLandOnTheirCharactersPastNonASCIIText() throws {
        let code = "let s = \"тест 🙂\" // ok\n"
        let runs = try #require(TextHighlight.runs(code, language: "swift", palette: [], foreground: 0xD4D4D4,
                                                   background: 0x1E1E1E, dark: true))
        let comment = try #require(runs.first { $0.italic })
        let shown = (code as NSString).substring(with: NSRange(location: comment.start, length: comment.length))
        #expect(shown.hasPrefix("// ok"))
    }
}
