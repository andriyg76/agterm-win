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

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func inlineAndReferenceImagesInsideTheFolderResolve() throws {
        let shot = try touch("img/shot.png")
        let ref = try touch("ref.jpg")
        let markdown = "![a](img/shot.png) ![b](./img/shot.png) ![c][r]\n\n[r]: ref.jpg\n"

        let found = MarkdownPage.imageReferences(in: markdown, folder: folder)

        #expect(found == [image("img/shot.png", shot), image("./img/shot.png", shot), image("ref.jpg", ref)])
    }
    #endif

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func spacedAndNonASCIINamesAreKeyedDecoded() throws {
        let spaced = try touch("my shot.png")
        let accented = try touch("café.png")

        let found = MarkdownPage.imageReferences(in: "![a](<my shot.png>) ![b](my%20shot.png) ![c](café.png)", folder: folder)

        #expect(found == [image("my shot.png", spaced), image("café.png", accented)])
    }
    #endif

    @Test(arguments: ["https://x.io/a.png", "data:image/png;base64,AA==", "../outside.png", "~/a.png", "/etc/hosts", "img/missing/../../.."])
    func remoteDataAndEscapingReferencesAreLeftOut(_ reference: String) throws {
        #expect(MarkdownPage.imageReferences(in: "![x](\(reference))", folder: folder).isEmpty)
    }

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func anAbsoluteOrFileReferenceInsideTheFolderResolves() throws {
        let shot = try touch("img/shot.png")

        #expect(MarkdownPage.localPath(shot, folder: folder) == shot)
        #expect(MarkdownPage.localPath("file://" + shot, folder: folder) == nil, "the renderer drops file: sources, so none is read")
    }
    #endif

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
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
    #endif

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func remoteReferencesIgnoreSymlinksOnThisMac() throws {
        let fm = FileManager.default
        let outside = fm.temporaryDirectory.appendingPathComponent("agterm-md-out-\(UUID().uuidString).png").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: outside))
        defer { try? fm.removeItem(atPath: outside) }
        try fm.createSymbolicLink(atPath: folder + "/out.png", withDestinationPath: outside)

        let found = MarkdownPage.remoteImageReferences(in: "![o](out.png) ![m](img/missing.png) ![e](../up.png)", folder: folder)

        #expect(found == [image("out.png", folder + "/out.png"), image("img/missing.png", folder + "/img/missing.png")])
    }
    #endif

    @Test(arguments: [("a.png", "/f/a.png"), ("img/../b.png", "/f/b.png"), ("/f/c.png", "/f/c.png")] as [(String, String)])
    func lexicalPathJoinsAndNormalizesInsideTheFolder(reference: String, expected: String) {
        #expect(MarkdownPage.lexicalPath(reference, folder: "/f") == expected)
    }

    @Test(arguments: ["../a.png", "/etc/hosts", "~/a.png", "https://x.io/a.png", "", "."])
    func lexicalPathRefusesWhatLeavesTheFolder(_ reference: String) {
        #expect(MarkdownPage.lexicalPath(reference, folder: "/f") == nil)
    }

    @Test func lexicalPathTakesAWindowsServersFolderInEitherSpelling() {
        #expect(MarkdownPage.lexicalPath("img\\a.png", folder: "D:\\docs") == "D:/docs/img/a.png")
        #expect(MarkdownPage.lexicalPath("/D:/docs/b.md", folder: "D:/docs") == "D:/docs/b.md")
        #expect(MarkdownPage.lexicalPath("a.png", folder: "/D:/docs") == "/D:/docs/a.png")
        #expect(MarkdownPage.lexicalPath("a.png", folder: "/d:/docs") == "/d:/docs/a.png")
        #expect(MarkdownPage.lexicalPath("img\\a.png", folder: "\\\\srv\\share\\docs") == "//srv/share/docs/img/a.png")
        #expect(MarkdownPage.lexicalPath("../../other/a.png", folder: "//srv/share/docs") == nil)
        for escape in ["..\\x.png", "C:/docs/a.png", "D:/docsx/a.png", "/etc/hosts"] {
            #expect(MarkdownPage.lexicalPath(escape, folder: "D:/docs") == nil)
        }
        #expect(MarkdownPage.lexicalPath("C:/a.png", folder: "/f") == nil)
        #expect(MarkdownPage.lexicalPath("d:/Docs/a.png", folder: "D:/docs") == "d:/Docs/a.png")
        #expect(MarkdownPage.lexicalPath("/Srv/a.png", folder: "/srv") == nil)
        #expect(MarkdownPage.folder(of: "D:\\docs\\page.md") == "D:\\docs")
        #expect(MarkdownPage.folder(of: "/srv/docs/page.md") == "/srv/docs")
        #expect(MarkdownPage.folder(of: "/srv/a\\b.md") == "/srv")
    }

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func aSymlinkedFolderStillContainsItsOwnPictures() throws {
        let fm = FileManager.default
        let link = fm.temporaryDirectory.appendingPathComponent("agterm-md-link-\(UUID().uuidString)").path
        try fm.createSymbolicLink(atPath: link, withDestinationPath: folder)
        defer { try? fm.removeItem(atPath: link) }
        let shot = try touch("img/shot.png")

        #expect(MarkdownPage.imageReferences(in: "![s](img/shot.png)", folder: link) == [image("img/shot.png", shot)])
    }
    #endif

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func aLinkGrantNamesTheCanonicalFileAndItsFolder() throws {
        let fm = FileManager.default
        let readme = try touch("README.md")
        let link = fm.temporaryDirectory.appendingPathComponent("agterm-md-link-\(UUID().uuidString)").path
        try fm.createSymbolicLink(atPath: link, withDestinationPath: folder)
        defer { try? fm.removeItem(atPath: link) }

        #expect(MarkdownPage.linkGrant(for: readme) == MarkdownLinkGrant(path: readme, root: folder))
        #expect(MarkdownPage.linkGrant(for: link + "/README.md") == MarkdownLinkGrant(path: readme, root: folder))
    }
    #endif

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func aSymlinkedFirstFileIsGrantedItsTargetsFolder() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder + "/docs", withIntermediateDirectories: true)
        let target = try touch("docs/README.md")
        try fm.createSymbolicLink(atPath: folder + "/README.md", withDestinationPath: target)

        #expect(MarkdownPage.linkGrant(for: folder + "/README.md") == MarkdownLinkGrant(path: target, root: folder + "/docs"))
    }
    #endif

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

    #if !os(Windows) // resolves POSIX paths; agterm-win's markdown pages are #156
    @Test func aLinkedDocumentInsideTheRootIsReadAtItsNormalizedRequestedPath() throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder + "/sub", withIntermediateDirectories: true)
        let grant = MarkdownLinkGrant(path: try touch("README.md"), root: folder)
        let nested = try touch("sub/b.markdown")
        try fm.createSymbolicLink(atPath: folder + "/alias.md", withDestinationPath: nested)

        #expect(MarkdownPage.linkedDocument(grant.path, grant: grant) == grant.path)
        #expect(MarkdownPage.linkedDocument(nested, grant: grant) == nested)
        #expect(MarkdownPage.linkedDocument(folder + "/sub/../README.md", grant: grant) == folder + "/README.md")
        #expect(MarkdownPage.linkedDocument(folder + "/alias.md", grant: grant) == folder + "/alias.md")
    }
    #endif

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
                          folder + "/notes.txt", folder, folder + "/", "sub/b.md", "", folder + "/.env\0.md"] {
            #expect(MarkdownPage.linkedDocument(requested, grant: grant) == nil, "\(requested)")
        }
    }

    @Test func linksAreFlaggedOnlyWhenAsked() {
        let flag = #"data-links="local""#
        #expect(!MarkdownPage.html(markdown: "x", images: .init(), style: "").contains(flag))
        #expect(MarkdownPage.html(markdown: "x", images: .init(), style: "", links: true).contains(flag))
    }

    @Test func remoteReferencesSkipAMarkdownSpelledPicture() {
        let found = MarkdownPage.remoteImageReferences(in: "![d](guide.md) ![m](x.MARKDOWN) ![p](a.png)", folder: "/f")

        #expect(found == [image("a.png", "/f/a.png")])
    }

    @Test func limitsAreSet() {
        #expect(MarkdownPage.maxBytes == 4 << 20)
        #expect(MarkdownPage.maxImageBytes == 32 << 20)
        #expect(MarkdownPage.maxImagePixels == ImagePage.maxPixels)
    }

    @Test(arguments: [
        ("https://ex.com/a", true, "web"), ("HTTP://EX.COM", false, "web"), ("mailto:x@y.z", true, "text"),
        ("ftp://x", true, "text"), ("C:/x.md", true, "text"), ("#%D0%B7%D0%B0", false, "fragment:за"), ("#a%23b", true, "fragment:a#b"),
        ("#a#b", true, "text"), ("sub/b.md#x", true, "document:sub/b.md#x"), ("sub/b.md", false, "text"),
        ("../up.md", true, "document:../up.md"), ("/abs.md", true, "text"), ("back%5Cslash.md", true, "document:back\\slash.md"),
        ("my%20doc.MD?q#f", true, "document:my doc.MD#f"), ("notes.txt", true, "text"),
    ])
    func aLinkIsFollowedOnlyAsRenderJsFollowsIt(href: String, links: Bool, expected: String) {
        let found: String = switch MarkdownLink(href, links: links) {
        case .web: "web"
        case .fragment(let slug): "fragment:" + slug
        case .document(let path, let fragment): "document:" + path + (fragment.map { "#" + $0 } ?? "")
        case nil: "text"
        }
        #expect(found == expected)
    }

    @Test func headingSlugsMatchRenderJs() {
        let headings = ["Hello World", "Hello World", "hello-world", "Заголовок Тест", "Cafe\u{301}", "C++ & Rust!", "x-1", "x", "x",
                        "İstanbul", "emoji 🚀 here"]
        #expect(MarkdownLink.slugs(headings) == ["hello-world", "hello-world-1", "hello-world-2", "заголовок-тест", "cafe", "c--rust",
                                                 "x-1", "x", "x-2", "istanbul", "emoji--here"])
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
