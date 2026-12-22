import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct FilePageContentTests {
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8)
        + [0, 0, 0x01, 0x2C, 0, 0, 0, 0xC8, 8, 6, 0, 0, 0]

    private func folder(_ files: [String: Data]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files { try data.write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    private func assets() throws -> PageAssets {
        try PageAssets(root: folder(["markdown-it-14.1.0.min.js": Data("md()".utf8), "highlight-11.11.1.min.js": Data("hl()".utf8),
                                     "render.js": Data("render()".utf8), "text.js": Data("text()".utf8),
                                     "page.css": Data("p{}".utf8), "text.css": Data("t{}".utf8)]))
    }

    @Test func eachSupportedPictureReportsItsHeaderSize() {
        #expect(ImageHeader.size(Data(Self.png)).map { [$0.width, $0.height] } == [300, 200])
        let gif = Array("GIF89a".utf8) + [0x40, 0x01, 0xF0, 0x00]
        #expect(ImageHeader.size(Data(gif)).map { [$0.width, $0.height] } == [320, 240])
        let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x04, 0, 0, 0xFF, 0xC0, 0x00, 0x11, 0x08, 0x00, 0x78, 0x00, 0xA0, 0x03]
        #expect(ImageHeader.size(Data(jpeg)).map { [$0.width, $0.height] } == [160, 120])
        let webp = Array("RIFF".utf8) + [0, 0, 0, 0] + Array("WEBPVP8X".utf8) + [10, 0, 0, 0, 0, 0, 0, 0] + [0x3F, 0x01, 0x00, 0xC7, 0x00, 0x00]
        #expect(ImageHeader.size(Data(webp)).map { [$0.width, $0.height] } == [320, 200])
        #expect(ImageHeader.size(Data("not a picture".utf8)) == nil)
    }

    @Test func aMarkdownPageEmbedsItsLocalPicturesAndRunsTheRenderer() throws {
        let pictures = try folder(["chart.png": Data(Self.png)])
        let page = try FilePageContent.markdown("# Title\n![chart](chart.png) ![gone](missing.png) ![out](../chart.png)", folder: pictures.path,
                                                assets: assets()).get()
        #expect(page.html.components(separatedBy: ";base64,").count == 2)
        #expect(page.scripts == "md();\nhl();\nrender();\n" + PageEscapeKeys.script && !page.blockNetwork)
    }

    @Test func aViewerKeepsScriptsOnBehindItsOwnPolicyAndADocumentTurnsThemOff() throws {
        let markdown = try FilePageContent.markdown("<script>x()</script>", folder: nil, assets: assets()).get()
        #expect(markdown.pageScripts && markdown.html.contains("content=\"default-src 'none';") && !markdown.html.contains("script-src"))
        #expect(try FilePageContent.text("<html></html>", assets: assets()).get().pageScripts)
        #expect(try !FilePageContent.document(Data("<p>hi</p>".utf8), path: "a.html").get().pageScripts)
    }

    @Test func aTextPageBridgesItsReportsToWebView2() throws {
        let page = try FilePageContent.text("<html></html>", assets: assets()).get()
        #expect(page.scripts?.hasPrefix("window.webkit={messageHandlers:{agtermTextPage:") == true)
        #expect(page.scripts?.hasSuffix("hl();\ntext();\n" + PageEscapeKeys.script) == true)
    }

    @Test func aMissingRendererRefusesThePage() throws {
        let empty = PageAssets(root: try folder([:]))
        #expect(throws: PageFailure("Markdown renderer resources are not bundled")) {
            try FilePageContent.markdown("x", folder: nil, assets: empty).get()
        }
        #expect(throws: PageFailure("Text renderer resources are not bundled")) { try FilePageContent.text("x", assets: empty).get() }
    }

    @Test func aDocumentPageLoadsNothingAndRefusesBinary() throws {
        let page = try FilePageContent.document(Data("<p>hi</p>".utf8), path: "a.html").get()
        #expect(page.blockNetwork && page.scripts == nil && page.html.contains("Content-Security-Policy"))
        #expect(throws: PageFailure("not a UTF-8 html file: b.html")) { try FilePageContent.document(Data([0xFF, 0xFE, 0]), path: "b.html").get() }
    }

    @Test func aLogTailThatMovedOnCountsTheLinesItDropped() {
        let stamp = BoundedFile.FileStamp(device: 1, inode: 2, size: 12, modifiedSeconds: 0, modifiedNanoseconds: 0)
        let old = LogTail.snapshot(Data("one\ntwo\nthree\n".utf8), offset: 0, maxLines: 10)
        let new = LogTail.snapshot(Data("\ntwo\nthree\nfour\n".utf8), offset: 3, maxLines: 10)
        let grown = BoundedFile.FileStamp(device: 1, inode: 2, size: 19, modifiedSeconds: 1, modifiedNanoseconds: 0)
        #expect(LogShift.shift(from: old, stamp: stamp, to: new, stamp: grown) == LogShift.Shift(dropped: 1))
        let other = BoundedFile.FileStamp(device: 1, inode: 3, size: 4, modifiedSeconds: 2, modifiedNanoseconds: 0)
        #expect(LogShift.shift(from: old, stamp: stamp, to: new, stamp: other).replaced)
    }
}
