import Foundation
import Testing
import agtermCore
@testable import AgtermWinKit

struct HtmlPageAddressTests {
    let id = UUID()

    @Test(arguments: [#"C:\Users\me\page\index.html"#, "/home/me/page/index.html"])
    func aPathRoundTripsThroughThePagesOrigin(_ path: String) throws {
        let url = try #require(HtmlPageAddress.url(page: id, path: path))
        #expect(HtmlPageAddress.path(of: url.absoluteString, page: id) == path.replacingOccurrences(of: "\\", with: "/"))
    }

    @Test
    func aRelativeFileResolvesBesideThePage() throws {
        let page = try #require(HtmlPageAddress.url(page: id, path: #"C:\Users\me\my page\index.html"#))
        let image = try #require(URL(string: "a.png", relativeTo: page)).absoluteString
        #expect(HtmlPageAddress.path(of: image, page: id) == "C:/Users/me/my page/a.png")
    }

    @Test
    func anotherPagesOriginIsNotThisPages() throws {
        let other = try #require(HtmlPageAddress.url(page: UUID(), path: "/a/index.html"))
        #expect(HtmlPageAddress.path(of: other.absoluteString, page: id) == nil)
        #expect(HtmlPageAddress.path(of: "https://example.com/a/index.html", page: id) == nil)
    }

    @Test
    func withoutAGrantAPageReadsOnlyItsOwnFile() throws {
        let folder = try makeFolder()
        let page = folder.appendingPathComponent("index.html").path
        let source = HtmlSource.file(path: page, grantRoot: nil)
        #expect(HtmlPageAddress.localFile(page, source: source) != nil)
        #expect(HtmlPageAddress.localFile(folder.appendingPathComponent("a.png").path, source: source) == nil)
    }

    @Test
    func aGrantAdmitsFilesStrictlyInsideIt() throws {
        let folder = try makeFolder()
        let source = HtmlSource.file(path: folder.appendingPathComponent("index.html").path, grantRoot: folder.path)
        #expect(HtmlPageAddress.localFile(folder.appendingPathComponent("a.png").path, source: source) != nil)
        #expect(HtmlPageAddress.localFile(folder.appendingPathComponent("sub/b.css").path, source: source) != nil)
        #expect(HtmlPageAddress.localFile(folder.path, source: source) == nil)
        #expect(HtmlPageAddress.localFile(folder.appendingPathComponent("../outside.txt").path, source: source) == nil)
        #expect(HtmlPageAddress.localFile(folder.path + "-sibling/x.png", source: source) == nil)
    }

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("page-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
