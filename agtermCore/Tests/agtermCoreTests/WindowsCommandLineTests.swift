import Testing
@testable import agtermCore

struct WindowsCommandLineTests {
    @Test func splitReadsArgvZeroWithoutEscapes() {
        #expect(WindowsCommandLine.split(#""C:\Program Files\node.exe" app.js"#) == [#"C:\Program Files\node.exe"#, "app.js"])
        #expect(WindowsCommandLine.split(#"C:\Windows\cmd.exe /k  "prompt $P$G""#) == [#"C:\Windows\cmd.exe"#, "/k", "prompt $P$G"])
    }

    @Test func splitFollowsTheBackslashAndQuoteRules() {
        #expect(WindowsCommandLine.split(#"x a\\\"b c\\"d e" f\g"#) == ["x", #"a\"b"#, #"c\d e"#, #"f\g"#])
        #expect(WindowsCommandLine.split(#"x "a""b" """#) == ["x", #"a"b"#, ""])
    }

    @Test(arguments: [["git.exe", "commit", "-m", #"say "hi" \ there\"#, ""], [#"C:\a b\c.exe"#, #"\\server\share\"#]])
    func splitReadsWhatQuotedWrote(argv: [String]) {
        #expect(WindowsCommandLine.split(argv.map(WindowsCommandLine.quoted).joined(separator: " ")) == argv)
    }
}
