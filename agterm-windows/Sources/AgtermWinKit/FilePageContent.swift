import Foundation
import agtermCore

/// PageAssets are the renderer files the Mac bundles in `Resources/markdown`, read once. A missing file leaves its
/// renderer unavailable, which refuses the page rather than showing an empty document.
public struct PageAssets: Sendable {
    public let markdownScript: String
    public let style: String
    public let textScript: String
    public let textStyle: String

    /// bridge gives `text.js` the WebKit handler it posts to, carried over WebView2's channel.
    static let bridge = "window.webkit={messageHandlers:{agtermTextPage:{postMessage:b=>window.chrome.webview.postMessage(b)}}};"

    public init(root: URL) {
        func read(_ name: String) -> String {
            (try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let highlight = read("highlight-11.11.1.min.js")
        let markdown = [read("markdown-it-14.1.0.min.js"), highlight, read("render.js")]
        // both are viewers, which close on an Esc their own layers leave (PageEscape)
        markdownScript = markdown.allSatisfy { !$0.isEmpty } ? (markdown + [PageEscape.script]).joined(separator: ";\n") : ""
        style = read("page.css")
        let text = [highlight, read("text.js")]
        textScript = text.allSatisfy { !$0.isEmpty } ? Self.bridge + "\n" + (text + [PageEscape.script]).joined(separator: ";\n") : ""
        textStyle = style + "\n" + read("text.css")
    }
}

/// PageFailure is why a page could not be built, worded for the page's failed state.
public struct PageFailure: Error, Equatable, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// FilePageContent is a markdown, text or document page built for WebView2: the document and what runs in it.
public struct FilePageContent: Equatable, Sendable {
    public let html: String
    /// scripts run once the DOM is parsed, as the Mac's document-end user scripts do; the page's own script stays off.
    public let scripts: String?
    /// blockNetwork is a document page's: its HTML came from a file a program named, so it may load nothing.
    public let blockNetwork: Bool
    /// pageScripts keeps WebView2's script switch on for a viewer, whose own CSP already refuses the document's
    /// scripts: the switch off also silences every listener `scripts` adds, which a Mac content world keeps.
    public let pageScripts: Bool

    /// markdown builds a page from `markdown` read beside `folder`, with the local pictures it names embedded within
    /// the page's budget; a picture left out renders as its alt text.
    public static func markdown(_ markdown: String, folder: String?, assets: PageAssets) -> Result<FilePageContent, PageFailure> {
        guard !assets.markdownScript.isEmpty, !assets.style.isEmpty else { return .failure(PageFailure("Markdown renderer resources are not bundled")) }
        let images = folder.map { embed(imageReferences(in: markdown, folder: $0)) } ?? MarkdownPage.Embedded()
        return .success(FilePageContent(html: MarkdownPage.html(markdown: markdown, images: images, style: assets.style),
                                        scripts: assets.markdownScript, blockNetwork: false, pageScripts: true))
    }

    public static func text(_ html: String, assets: PageAssets) -> Result<FilePageContent, PageFailure> {
        guard !assets.textScript.isEmpty else { return .failure(PageFailure("Text renderer resources are not bundled")) }
        return .success(FilePageContent(html: html, scripts: assets.textScript, blockNetwork: false, pageScripts: true))
    }

    public static func document(_ data: Data, path: String) -> Result<FilePageContent, PageFailure> {
        guard let html = DocumentPage.page(data) else { return .failure(PageFailure("not a UTF-8 html file: \(path)")) }
        return .success(FilePageContent(html: html, scripts: nil, blockNetwork: true, pageScripts: false))
    }

    /// readMarkdown reads a local markdown file through the shared bounded read.
    public static func readMarkdown(path: String) -> Result<String, PageFailure> {
        switch BoundedFile.read(path: path, maxBytes: MarkdownPage.maxBytes) {
        case .failure(.tooLarge): return .failure(PageFailure("markdown file too large (over \(MarkdownPage.maxBytes >> 20) MB): \(path)"))
        case .failure: return .failure(PageFailure("unreadable markdown file: \(path)"))
        case .success(let data):
            guard let text = String(data: data, encoding: .utf8) else { return .failure(PageFailure("not a UTF-8 text file: \(path)")) }
            return .success(text)
        }
    }

    public static func readDocument(path: String) -> Result<Data, PageFailure> {
        BoundedFile.read(path: path, maxBytes: DocumentPage.maxBytes).mapError {
            PageFailure($0 == .tooLarge ? "html file too large (over \(DocumentPage.maxBytes >> 20) MB): \(path)" : "unreadable html file: \(path)")
        }
    }

    /// imageReferences is `MarkdownPage.imageReferences` for a drive-letter folder, which the core's POSIX check refuses:
    /// references are judged lexically against a stand-in root, then mapped into `folder` and kept only while the
    /// symlink-resolved file stays inside it.
    static func imageReferences(in markdown: String, folder: String) -> [(reference: String, path: String)] {
        let stand = "/agterm-page/"
        let base = URL(fileURLWithPath: folder, isDirectory: true).standardizedFileURL
        let inside = comparable(base.resolvingSymlinksInPath().path) + "/"
        return MarkdownPage.remoteImageReferences(in: markdown, folder: String(stand.dropLast())).compactMap { image in
            guard image.path.hasPrefix(stand) else { return nil }
            let file = base.appendingPathComponent(String(image.path.dropFirst(stand.count))).standardizedFileURL
            return comparable(file.resolvingSymlinksInPath().path).hasPrefix(inside) ? (image.reference, file.path) : nil
        }
    }

    // NTFS paths compare case-insensitively, and Foundation hands them back with either separator
    private static func comparable(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        while path.hasSuffix("/") { path.removeLast() }
        return path
    }

    static func embed(_ references: [(reference: String, path: String)]) -> MarkdownPage.Embedded {
        var embedded = MarkdownPage.Embedded(), read: [String: Int?] = [:]
        var bytes = 0, pixels = 0
        for image in references {
            if let known = read[image.path] {
                if let known { embedded.references[image.reference] = known }
                continue
            }
            guard read.count < MarkdownPage.maxImages, bytes < MarkdownPage.maxImageBytes, pixels < MarkdownPage.maxImagePixels else { continue }
            guard case .success(let data) = BoundedFile.read(path: image.path, maxBytes: MarkdownPage.maxImageBytes - bytes),
                  let mime = ImagePage.mimeType(sniffing: data), let size = ImageHeader.size(data),
                  ImagePage.allowsPixels(width: size.width, height: size.height),
                  pixels + size.width * size.height <= MarkdownPage.maxImagePixels else {
                read[image.path] = .some(nil)
                continue
            }
            bytes += data.count
            pixels += size.width * size.height
            embedded.uris.append("data:\(mime);base64,\(data.base64EncodedString())")
            read[image.path] = embedded.uris.count - 1
            embedded.references[image.reference] = embedded.uris.count - 1
        }
        return embedded
    }
}

/// ImageHeader reads a PNG, GIF, JPEG or WebP picture's pixel size from its header, as the budget check needs it
/// before anything decodes the picture.
public enum ImageHeader {
    public static func size(_ data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data.prefix(64 << 10))
        func big(_ at: Int, _ count: Int) -> Int? {
            guard at >= 0, at + count <= bytes.count else { return nil }
            return bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
        }
        func little(_ at: Int, _ count: Int) -> Int? {
            guard at >= 0, at + count <= bytes.count else { return nil }
            return bytes[at..<at + count].reversed().reduce(0) { $0 << 8 | Int($1) }
        }
        func positive(_ width: Int?, _ height: Int?) -> (width: Int, height: Int)? {
            guard let width, let height, width > 0, height > 0 else { return nil }
            return (width, height)
        }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return positive(big(16, 4), big(20, 4)) }
        if bytes.starts(with: Array("GIF8".utf8)) { return positive(little(6, 2), little(8, 2)) }
        if bytes.starts(with: Array("RIFF".utf8)), bytes.count >= 30, Array(bytes[8..<12]) == Array("WEBP".utf8) {
            switch String(decoding: bytes[12..<16], as: UTF8.self) {
            case "VP8 ": return positive(little(26, 2).map { $0 & 0x3FFF }, little(28, 2).map { $0 & 0x3FFF })
            case "VP8L":
                guard let bits = little(21, 4) else { return nil }
                return positive((bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1)
            case "VP8X": return positive(little(24, 3).map { $0 + 1 }, little(27, 3).map { $0 + 1 })
            default: return nil
            }
        }
        guard bytes.starts(with: [0xFF, 0xD8]) else { return nil }
        var at = 2
        while at + 9 < bytes.count {
            guard bytes[at] == 0xFF else { return nil }
            let marker = bytes[at + 1]
            if marker == 0xFF { at += 1; continue }
            if (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker) {
                return positive(big(at + 7, 2), big(at + 5, 2))
            }
            guard let length = big(at + 2, 2), length >= 2 else { return nil }
            at += 2 + length
        }
        return nil
    }
}
