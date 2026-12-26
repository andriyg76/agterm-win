import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct TerminalLinkTests {
    private func url(_ line: String, at index: Int) -> String? { TerminalLink.url(in: Array(line), at: index) }

    @Test func findsTheAddressUnderTheClick() {
        let line = "see https://agterm.com/docs for more"
        #expect(url(line, at: 4) == "https://agterm.com/docs")
        #expect(url(line, at: 26) == "https://agterm.com/docs")
        #expect(url(line, at: 2) == nil)
        #expect(url(line, at: 28) == nil)
    }

    @Test func trimsClosingPunctuationButKeepsBalancedParentheses() {
        #expect(url("(https://a.io/x).", at: 3) == "https://a.io/x")
        #expect(url("https://en.wikipedia.org/wiki/A_(b),", at: 0) == "https://en.wikipedia.org/wiki/A_(b)")
        #expect(url("'http://a.io/'", at: 5) == "http://a.io/")
    }

    @Test func aWordAHudCutIsClipped() {
        let row = Array("see https://example.co… or ~/a.txt")
        #expect(TerminalLink.clipped(row, at: 6))
        #expect(!TerminalLink.clipped(row, at: 30))
    }

    @Test func wwwGetsHTTPS() {
        #expect(url("go to www.example.org now", at: 8) == "https://www.example.org")
    }

    @Test func anSshAddressIsALinkWhenALoginCanOpenIt() {
        #expect(url("log in: ssh://dev@box:2222.", at: 12) == "ssh://dev@box:2222")
        #expect(url("remote git+ssh://git@github.com/a/b.git", at: 12) == nil)
    }

    @Test func otherSchemesAndBareWordsDoNotOpen() {
        #expect(url(#"file:///C:/Windows/notepad.exe"#, at: 3) == nil)
        #expect(url("example.org", at: 3) == nil)
        #expect(url("https://", at: 2) == nil)
        #expect(url("x=https://a.io", at: 0) == nil)
        #expect(url("x=https://a.io", at: 3) == "https://a.io")
    }

    /// screen lays `rows` out `width` cells wide, the ones ending in `\` wrapped by the terminal
    private func screen(_ rows: [String], width: Int) -> (Int) -> TerminalLink.Line? {
        { index in
            guard rows.indices.contains(index) else { return nil }
            var row = rows[index]
            let wrapped = row.hasSuffix("\\")
            if wrapped { row.removeLast() }
            let runes = row.unicodeScalars.map(\.value) + Array(repeating: 0, count: max(0, width - row.unicodeScalars.count))
            return TerminalLink.Line(runes: runes, wrapped: wrapped)
        }
    }

    private func link(_ rows: [String], width: Int, row: Int, column: Int) -> String? {
        let line = TerminalLink.logical(at: row, column: column, line: screen(rows, width: width))
        return TerminalLink.url(in: line.text, at: line.index)
    }

    @Test func anAddressAProgramBrokeAtTheEdgeJoinsItsIndentedRest() {
        let rows = ["  files, including Abstract.java",
                    "  (https://stash.example/browse/src/main/Abstr",
                    "  act.java?at=539a). Workspace rules require",
                    "  definitions."]
        #expect(link(rows, width: 46, row: 1, column: 10) == "https://stash.example/browse/src/main/Abstract.java?at=539a")
        #expect(link(rows, width: 46, row: 2, column: 5) == "https://stash.example/browse/src/main/Abstract.java?at=539a")
        #expect(link(rows, width: 46, row: 2, column: 30) == nil)
    }

    @Test func aQuoteGutterBothRowsShareIsDroppedWithTheIndent() {
        let quoted = ["  ▎ (https://stash.example/browse/Abstr", "  ▎ act.java?at=539a) rules"]
        #expect(link(quoted, width: 40, row: 1, column: 6) == "https://stash.example/browse/Abstract.java?at=539a")
        #expect(link(quoted, width: 40, row: 0, column: 10) == "https://stash.example/browse/Abstract.java?at=539a")
    }

    @Test func anAddressTheTerminalWrappedJoinsAsIs() {
        #expect(link(["see https://a.io/lo\\", "ng/x done"], width: 19, row: 1, column: 1) == "https://a.io/long/x")
    }

    @Test func aRowShortOfTheEdgeOrAnUnindentedNextRowStaysAlone() {
        #expect(link(["see https://a.io/x", "  more"], width: 40, row: 0, column: 6) == "https://a.io/x")
        #expect(link(["see https://a.io/x", "more"], width: 18, row: 0, column: 6) == "https://a.io/x")
    }

    private func path(_ line: String, at index: Int) -> String? { TerminalLink.path(in: Array(line), at: index) }

    @Test func findsThePathUnderTheClick() {
        #expect(path(#"type C:\Users\me\notes.md now"#, at: 8) == #"C:\Users\me\notes.md"#)
        #expect(path("open (src/main.swift:42)", at: 9) == "src/main.swift:42")
        #expect(path(#"see .\README.md"#, at: 5) == #".\README.md"#)
        #expect(path("at file:///C:/x/a.png", at: 4) == "file:///C:/x/a.png")
        #expect(path("see /home/me/a.txt", at: 6) == "/home/me/a.txt")
        #expect(path(#"C:\Users\me>dir"#, at: 3) == #"C:\Users\me"#)
    }

    @Test func wordsWithoutASeparatorUNCAndOtherSchemesAreNoPath() {
        #expect(path("plain words here", at: 2) == nil)
        #expect(path(#"\\server\share\a.md"#, at: 4) == nil)
        #expect(path("https://a.io/x", at: 3) == nil)
        #expect(path("ssh://host/x", at: 3) == nil)
    }

    @Test func drivePathsRoundTripThroughCoresSpelling() {
        #expect(TerminalLink.portable(#"C:\Users\me\a.md"#) == "/C:/Users/me/a.md")
        #expect(TerminalLink.portable(#"src\a.md:3"#) == "src/a.md:3")
        #expect(TerminalLink.portable("https://a.io/x") == "https://a.io/x")
        #expect(TerminalLink.native("/C:/Users/me/a.md") == #"C:\Users\me\a.md"#)
    }

    @Test func aDrivePathRoutesAsAPageOverItsSession() {
        let session = UUID()
        let route = LinkPolicy.route(for: TerminalLink.portable(#"C:\work\notes.md"#), mode: .overlay, origin: .pane(session))
        guard case .markdown(let url, let routed, _) = route else { Issue.record("routed \(route)"); return }
        #expect(routed == session)
        #expect(TerminalLink.native(url.path) == #"C:\work\notes.md"#)
        let located = LinkPolicy.locations(for: TerminalLink.portable(#"src\a.swift:42"#), origin: .pane(session), cwd: "/C:/work")
        #expect(located.contains(LinkPolicy.LinkLocation(path: "/C:/work/src/a.swift", line: 42)))
    }

    @Test func rowSkipsWideTailsAndMapsTheClickedCell() {
        let runes: [UInt32] = [0x4F60, TerminalLink.wideTail, 0x20, 0x61, 0]
        let row = TerminalLink.row(runes, column: 1)
        #expect(String(row.text) == "你 a ")
        #expect(row.index == 0)
        #expect(TerminalLink.row(runes, column: 3).index == 2)
    }
}
