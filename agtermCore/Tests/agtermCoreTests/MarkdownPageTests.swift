import Foundation
import Testing
@testable import agtermCore

struct MarkdownPageTests {
    private let folder: String

    init() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-md-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url.appendingPathComponent("img"), withIntermediateDirectories: true)
        folder = url.resolvingSymlinksInPath().path
    }

    private func image(_ reference: String, _ path: String) -> MarkdownPage.Image {
        MarkdownPage.Image(reference: reference, path: path)
    }

    private func touch(_ relative: String) throws -> String {
        let path = folder + "/" + relative
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        return path
    }

    @Test func theSourceAndTheImageMapStayInertText() {
        let source = "</pre><script>alert(1)</script> <img src=x onerror=y> & \"q\" 'a'"
        let images = MarkdownPage.Embedded(uris: ["data:image/png;base64,AA=="], references: ["a\"><script>": 0])
        let html = MarkdownPage.html(markdown: source, images: images, style: "p{}")

        #expect(!html.contains("<script>"))
        #expect(!html.contains("<img"))
        #expect(html.contains("&lt;/pre&gt;&lt;script&gt;alert(1)&lt;/script&gt; &lt;img src=x onerror=y&gt; &amp; &quot;q&quot; &#39;a&#39;"))
        #expect(html.contains(#"data-images="{&quot;references&quot;:{&quot;a\&quot;&gt;&lt;script&gt;&quot;:0},&quot;uris&quot;:[&quot;data:image\/png;base64,AA==&quot;]}""#))
        #expect(html.contains("default-src 'none'; img-src data:; style-src 'unsafe-inline'"))
        #expect(html.contains("<style>p{}</style>"))
    }

    // regression: a quote or bracket fused with a combining mark is one Character and skipped escaping
    @Test func aMetacharacterFollowedByACombiningMarkIsStillEscaped() {
        let images = MarkdownPage.Embedded(uris: ["data:image/png;base64,AA=="], references: ["x\"\u{301} data-test=1.png": 0])
        let html = MarkdownPage.html(markdown: "<\u{301}b>", images: images, style: "")

        #expect(html.contains("x\\&quot;\u{301} data-test=1.png"))
        #expect(html.contains("&lt;\u{301}b&gt;"))
    }

    @Test(arguments: ["https://x.io/a.png", "data:image/png;base64,AA==", "../outside.png", "~/a.png", "/etc/hosts", "img/missing/../../.."])
    func remoteDataAndEscapingReferencesAreLeftOut(_ reference: String) throws {
        #expect(MarkdownPage.imageReferences(in: "![x](\(reference))", folder: folder).isEmpty)
    }

    @Test func anOutwardSymlinkIsRefusedAndAnInwardOneResolvesToItsTarget() throws {
        let fm = FileManager.default
        let outside = fm.temporaryDirectory.appendingPathComponent("agterm-md-out-\(UUID().uuidString).png").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createSymbolicLink(atPath: folder + "/out.png", withDestinationPath: outside)
        let shot = try touch("img/shot.png")
        try fm.createSymbolicLink(atPath: folder + "/in.png", withDestinationPath: shot)

        let found = MarkdownPage.imageReferences(in: "![o](out.png) ![i](in.png) ![s](img/shot.png)", folder: folder)

        #expect(found == [image("in.png", shot), image("img/shot.png", shot)])
    }

    @Test(arguments: ["../a.png", "/etc/hosts", "~/a.png", "https://x.io/a.png", "", "."])
    func lexicalPathRefusesWhatLeavesTheFolder(_ reference: String) {
        #expect(MarkdownPage.lexicalPath(reference, folder: "/f") == nil)
    }

    @Test func noGrantForTheRootOrHomeFolderOrANonMarkdownTarget() throws {
        let fm = FileManager.default
        let home = try touch("README.md").replacingOccurrences(of: "/README.md", with: "")
        let alias = fm.temporaryDirectory.appendingPathComponent("agterm-md-home-\(UUID().uuidString)").path
        try fm.createSymbolicLink(atPath: alias, withDestinationPath: home)
        defer { try? fm.removeItem(atPath: alias) }
        let notes = try touch("notes.txt")
        try fm.createSymbolicLink(atPath: folder + "/disguised.md", withDestinationPath: notes)

        #expect(MarkdownPage.linkGrant(for: "/README.md") == nil)
        #expect(MarkdownPage.linkGrant(for: folder + "/README.md", home: home) == nil)
        #expect(MarkdownPage.linkGrant(for: alias + "/README.md", home: home) == nil)
        #expect(MarkdownPage.linkGrant(for: folder + "/disguised.md") == nil)
        #expect(MarkdownPage.linkGrant(for: "README.md") == nil)
    }

    @Test func aLinkedDocumentOutsideTheRootOrNotMarkdownIsRefused() throws {
        let fm = FileManager.default
        let grant = MarkdownLinkGrant(path: try touch("README.md"), root: folder)
        let outside = fm.temporaryDirectory.appendingPathComponent("agterm-md-out-\(UUID().uuidString).md").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createSymbolicLink(atPath: folder + "/out.md", withDestinationPath: outside)
        let env = try touch(".env")
        try fm.createSymbolicLink(atPath: folder + "/guide.md", withDestinationPath: env)
        _ = try touch("notes.txt")

        for requested in [folder + "/../x.md", outside, "/etc/x.md", folder + "/out.md", folder + "/guide.md",
                          folder + "/notes.txt", folder, folder + "/", "sub/b.md", ""] {
            #expect(MarkdownPage.linkedDocument(requested, grant: grant) == nil, "\(requested)")
        }
    }
}

/// EscapedTests guard the escape every generated page puts a file's or another program's text through: the byte walk
/// must give the scalar walk's output exactly, and stay linear on a page-sized text.
struct EscapedTests {
    /// scalarWalk is the implementation escaped replaced, quadratic in the number of escapes, kept as the reference.
    private func scalarWalk(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out.append(contentsOf: "&amp;".unicodeScalars)
            case "<": out.append(contentsOf: "&lt;".unicodeScalars)
            case ">": out.append(contentsOf: "&gt;".unicodeScalars)
            case "\"": out.append(contentsOf: "&quot;".unicodeScalars)
            case "'": out.append(contentsOf: "&#39;".unicodeScalars)
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    @Test func matchesTheScalarWalk() {
        let ascii = String(String.UnicodeScalarView((0..<128).compactMap(Unicode.Scalar.init)))
        let lone: [UInt16] = [0x3C, 0xD800, 0x22, 0xDC00, 0x27]
        var samples = [
            "", ascii, "a\u{0}<b>\u{0}", "line\r\nnext\rlast\n", "\u{2028}<\u{2029}>", "👍🏽&👨‍👩‍👧<\"'>🇺🇦",
            "\"\u{301}'\u{308}<\u{20DD}&\u{0}", "</div><script>alert('x')</script>", "&amp;&lt;already&gt;",
            NSString(string: "bridged <\"&'>").description, String(decoding: [0x3C, 0xFF, 0xC3, 0x28, 0x26, 0xE2, 0x82], as: UTF8.self),
            String(data: Data([0x3C, 0xE9, 0x22, 0xFC, 0x26]), encoding: .isoLatin1) ?? "", String(decoding: lone, as: UTF16.self),
            NSString(characters: lone, length: lone.count) as String,
        ]
        var generator = SystemRandomNumberGenerator()
        let palette: [Unicode.Scalar] = ["&", "<", ">", "\"", "'", "a", "\u{0}", "\r", "\n", "\u{7F}", "\u{80}", "é",
                                         "\u{301}", "\u{2028}", "\u{FEFF}", "\u{FFFD}", "中", "😀", "\u{1F3FD}", "\u{200D}"]
        for _ in 0..<500 {
            samples.append(String(String.UnicodeScalarView((0..<Int.random(in: 0...40, using: &generator)).map { _ in
                palette.randomElement(using: &generator)!
            })))
        }
        for sample in samples {
            #expect(Array(MarkdownPage.escaped(sample).utf8) == Array(scalarWalk(sample).utf8), "\(Array(sample.unicodeScalars))")
        }
    }

    /// Four times the text takes about four times as long; the scalar walk copied the whole output per escape, so its
    /// time grew sixteenfold (1.6 s on 512 KB in a debug build). A ratio, not a deadline, so a slow or busy runner
    /// neither fails it nor hides a regression; the fastest of three runs drops a descheduled one.
    @Test func staysLinearOnAPageSizedText() {
        let line = "let x = a < b && c > \"d\" // naïve 👍\n"
        func fastest(_ bytes: Int) -> Duration {
            let text = String(repeating: line, count: bytes / 40)
            return (0..<3).map { _ in ContinuousClock().measure { _ = MarkdownPage.escaped(text) } }.min()!
        }
        let small = fastest(1 << 17), large = fastest(1 << 19)
        #expect(large < small * 10, "128 KB took \(small), 512 KB took \(large)")
    }
}
