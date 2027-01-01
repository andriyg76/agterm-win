import Foundation

/// MarkdownLinkGrant is what a markdown page may follow links within: its file and that file's folder, both with
/// symlinks resolved when the page opens and fixed for its life.
public struct MarkdownLinkGrant: Codable, Equatable, Sendable {
    public let path: String
    public let root: String

    public init(path: String, root: String) {
        self.path = path
        self.root = root
    }
}

/// MarkdownPage is the page a markdown overlay shows. The app reads the file and the local pictures it
/// references, and this builds the document a bundled renderer turns into HTML. The markdown comes from a
/// clicked path in untrusted output, so its text and the picture map travel as escaped, inert data; the page
/// can load only the `data:` pictures the app embedded.
public enum MarkdownPage {
    /// maxBytes bounds the markdown file a page reads.
    public static let maxBytes = 4 << 20
    /// maxImageBytes bounds the pictures one page embeds, all of them together.
    public static let maxImageBytes = 32 << 20
    /// maxImagePixels bounds the decoded pictures one page embeds, all of them together: the budget one image
    /// page has, since several small compressed files can promise more pixels than one large one.
    public static let maxImagePixels = ImagePage.maxPixels
    /// maxImages bounds the distinct picture files one page probes, a failed probe included. `render.js`
    /// separately shows at most this many picture occurrences.
    public static let maxImages = 256

    /// Image is one picture reference and the local file it may embed.
    public struct Image: Equatable, Sendable {
        /// reference is the reference as written, percent-decoded: the form the renderer looks it up by,
        /// since the two parsers encode a reference differently.
        public let reference: String
        public let path: String

        public init(reference: String, path: String) {
            self.reference = reference
            self.path = path
        }
    }

    /// Embedded is the pictures a page carries: each file's data URI once in `uris`, and every reference that
    /// names it as an index into them, so a picture referenced under many spellings is still one copy.
    public struct Embedded: Encodable, Equatable, Sendable {
        public var uris: [String] = []
        public var references: [String: Int] = [:]

        public init(uris: [String] = [], references: [String: Int] = [:]) {
            self.uris = uris
            self.references = references
        }
    }

    /// imageReferences lists each picture `markdown` references that names a file inside `folder`, the
    /// markdown file's own folder, after symlinks on both sides are resolved; in document order, each
    /// reference once. A remote, a `data:` or an escaping reference is left out and renders as its alt text.
    public static func imageReferences(in markdown: String, folder: String) -> [Image] {
        references(imageSources(in: markdown)) { localPath($0, folder: folder) }
    }

    /// imageReferences resolves picture `sources` a caller already took from its own parse, in document order, as
    /// the markdown form does.
    public static func imageReferences(sources: [String], folder: String) -> [Image] {
        references(sources) { localPath($0, folder: folder) }
    }

    /// frontmatter splits a leading YAML block off `markdown` as `render.js` does: `---` on the first line, the block,
    /// and a closing `---` that may carry trailing spaces or tabs, LF or CRLF. An unclosed opener stays markdown.
    public static func frontmatter(_ markdown: String) -> (yaml: String?, body: String) {
        let units = Array(markdown.utf16)
        func fence(_ at: Int) -> Bool { at + 3 <= units.count && units[at..<at + 3].allSatisfy { $0 == 0x2D } }
        func lineEnd(_ at: Int) -> Int? {
            if at < units.count, units[at] == 0x0A { return at + 1 }
            if at + 1 < units.count, units[at] == 0x0D, units[at + 1] == 0x0A { return at + 2 }
            return nil
        }
        guard fence(0), let start = lineEnd(3) else { return (nil, markdown) }
        for end in start..<units.count {
            guard let line = lineEnd(end), fence(line) else { continue }
            var after = line + 3
            while after < units.count, units[after] == 0x20 || units[after] == 0x09 { after += 1 }
            guard after == units.count || lineEnd(after) != nil else { continue }
            let rest = lineEnd(after) ?? units.count
            return (String(decoding: units[start..<end], as: UTF16.self), String(decoding: units[rest...], as: UTF16.self))
        }
        return (nil, markdown)
    }

    /// remoteImageReferences lists the same references for a markdown file on another Mac, `folder` being its
    /// folder there, checked lexically only; a markdown-spelled one is left out, since that Mac serves it as text.
    public static func remoteImageReferences(in markdown: String, folder: String) -> [Image] {
        remoteImageReferences(sources: imageSources(in: markdown), folder: folder)
    }

    #if !os(iOS)
    /// folderImageReferences resolves the picture `sources` of `document` on a Files page, which may lie anywhere in its `root`.
    public static func folderImageReferences(sources: [String], document: String, root: String) -> [Image] {
        references(sources) { isMarkdown($0) ? nil : FileTreeReader.picture($0, in: document, root: root) }
    }
    #endif

    /// remoteImageReferences resolves picture `sources` a caller already took from its own parse, as the markdown
    /// form does.
    public static func remoteImageReferences(sources: [String], folder: String) -> [Image] {
        references(sources) { isMarkdown($0) ? nil : lexicalPath($0, folder: folder) }
    }

    /// remoteImageReferences is `folderImageReferences` for a folder on another machine, which judges each one again as it reads it.
    public static func remoteImageReferences(sources: [String], document: String, root: String) -> [Image] {
        references(sources) { isMarkdown($0) ? nil : FileTree.picture($0, in: document, root: root).map { root + "/" + $0 } }
    }

    /// remoteImageReferences is the same for a caller with the whole markdown text.
    public static func remoteImageReferences(in markdown: String, document: String, root: String) -> [Image] {
        remoteImageReferences(sources: imageSources(in: markdown), document: document, root: root)
    }

    /// linkGrant is what a page opened on `path` may follow links within, nil when its links stay text: a relative
    /// path, a target that is not markdown, or a folder that is `/`, a drive's root or `home`, all judged with symlinks resolved.
    public static func linkGrant(for path: String, home: String = NSHomeDirectory()) -> MarkdownLinkGrant? {
        guard HtmlOverlay.isAbsolutePath(path) else { return nil }
        let file = real(path)
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().path
        guard isMarkdown(file), !isBroad(root),
              comparable(root, windows: foldsCase) != comparable(real(home), windows: foldsCase) else { return nil }
        return MarkdownLinkGrant(path: file, root: root)
    }

    /// linkedDocument is the path a link page reads for `requested`, an absolute path already percent-decoded:
    /// the request normalized, so its pictures come from the folder its links resolve against, or resolved when
    /// only its resolved form lies inside (an 8.3 spelling of a long root). Nil unless both the request and its
    /// resolved target are markdown strictly inside the grant's root, so a `guide.md` alias of a `.env` is refused.
    public static func linkedDocument(_ requested: String, grant: MarkdownLinkGrant) -> String? {
        guard HtmlOverlay.isAbsolutePath(requested), isMarkdown(requested),
              let file = localPath(requested, folder: grant.root), isMarkdown(file) else { return nil }
        return lexicalPath(requested, folder: grant.root) ?? file
    }

    static func isMarkdown(_ path: String) -> Bool {
        LinkPolicy.markdownExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    private static func references(_ sources: [String], path: (String) -> String?) -> [Image] {
        var found: [Image] = [], seen: Set<String> = []
        for source in sources {
            let reference = source.removingPercentEncoding ?? source
            guard seen.insert(reference).inserted, let path = path(reference) else { continue }
            found.append(Image(reference: reference, path: path))
        }
        return found
    }

    /// imageSources lists every picture reference in document order, as the parser hands it over. Off Darwin it
    /// needs swift-markdown, and without it a page embeds no pictures.
    static func imageSources(in markdown: String) -> [String] {
        #if canImport(Darwin)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return [] }
        return parsed.runs.compactMap { $0.imageURL?.relativeString }
        #elseif canImport(Markdown)
        return MarkdownImageCollector.sources(in: markdown)
        #else
        return []
        #endif
    }

    /// localPath is `reference` resolved, the form to read, nil unless it lies strictly inside `folder` resolved the
    /// same way. The lexical check runs first, so a reference outside the folder is refused without touching the
    /// filesystem; one it refuses on the folder's own drive or share is resolved too, since Windows spells one
    /// folder both `ANDRIJ~1` and long.
    static func localPath(_ reference: String, folder: String) -> String? {
        // Windows keeps a NUL in the resolved name, so `.env\0.md` passed as markdown and opening it read `.env`
        guard !reference.contains("\0"), let candidate = lexicalPath(reference, folder: folder) ?? onSameVolume(reference, as: folder),
              let root = lexicalForm(folder).map({ styled(LinkPolicy.lexicallyNormalizedAbsolutePath($0), as: folder) }) else { return nil }
        let file = real(candidate)
        return strictlyInside(real(root), file) ? file : nil
    }

    private static func onSameVolume(_ reference: String, as folder: String) -> String? {
        guard foldsCase, isWindows(folder), let path = lexicalForm(reference), let base = lexicalForm(folder) else { return nil }
        let volume = { (form: String) in form.lowercased().split(separator: "/").prefix(isUNC(folder) ? 2 : 1) }
        guard isUNC(reference) == isUNC(folder), volume(path) == volume(base) else { return nil }
        return styled(LinkPolicy.lexicallyNormalizedAbsolutePath(path), as: folder)
    }

    /// lexicalPath joins one decoded reference to `folder` and normalizes it without reading the filesystem,
    /// nil unless the result lies strictly inside the folder: no `~`, no scheme, no `..` escape. A NUL is refused
    /// because `open` ends the path there and would read another file than the one judged.
    /// A Windows folder (`D:\docs`, `\\server\share\docs`, or `/D:/docs` as a URL path) takes `\` as a separator and
    /// answers in the folder's own spelling.
    public static func lexicalPath(_ reference: String, folder: String) -> String? {
        guard let base = lexicalForm(folder), !reference.isEmpty, !reference.utf8.contains(0) else { return nil }
        let windows = isWindows(folder)
        let reference = windows ? reference.replacingOccurrences(of: "\\", with: "/") : reference
        let candidate: String
        if reference.hasPrefix("/") || (windows && isDrive(reference.prefix { $0 != "/" })) {
            guard let absolute = lexicalForm(reference) else { return nil }
            candidate = absolute
        } else if reference.hasPrefix("~") || hasScheme(reference) {
            return nil
        } else {
            candidate = base + "/" + reference
        }
        let root = comparable(LinkPolicy.lexicallyNormalizedAbsolutePath(base), windows: windows)
        let lexical = LinkPolicy.lexicallyNormalizedAbsolutePath(candidate)
        let folded = comparable(lexical, windows: windows)
        guard folded != root, folded.hasPrefix(root == "/" ? "/" : root + "/") else { return nil }
        return styled(lexical, as: folder)
    }

    /// folder is the folder of `path`, a page's absolute path on its origin, split lexically so a Windows origin's
    /// `D:\docs\page.md` gives `D:\docs` on any viewer; nil for a relative path.
    public static func folder(of path: String) -> String? {
        guard lexicalForm(path) != nil else { return nil }
        let windows = isWindows(path)
        guard let cut = path.lastIndex(where: { $0 == "/" || (windows && $0 == "\\") }), cut > path.startIndex else {
            return path.hasPrefix("/") ? "/" : nil
        }
        return String(path[..<cut])
    }

    /// lexicalForm is `path` rooted at a single `/` for the lexical checks, nil when it is not absolute: a POSIX path
    /// as is, `D:\docs` as `/D:/docs`, a UNC path `\\server\share` (or `//server/share`) as `/server/share`.
    private static func lexicalForm(_ path: String) -> String? {
        let forward = path.replacingOccurrences(of: "\\", with: "/")
        if isUNC(path) { return "/" + forward.drop { $0 == "/" } }
        if path.hasPrefix("/") { return path }
        let drive = forward.prefix { $0 != "/" }
        return isDrive(drive) && (forward.count == 2 || forward.dropFirst(2).first == "/") ? "/" + forward : nil
    }

    private static func isUNC(_ path: String) -> Bool { path.hasPrefix("\\\\") || path.hasPrefix("//") }

    private static func isWindows(_ folder: String) -> Bool {
        isUNC(folder) || !folder.hasPrefix("/") || folder.split(separator: "/").first.map(isDrive) == true
    }

    /// isBroad is true for `/`, a drive's root and a share's root, which no page's links may span.
    private static func isBroad(_ folder: String) -> Bool {
        guard let form = lexicalForm(folder) else { return true }
        let parts = LinkPolicy.lexicallyNormalizedAbsolutePath(form).split(separator: "/")
        return parts.isEmpty || (parts.count == 1 && isDrive(parts[0])) || (isUNC(folder) && parts.count <= 2)
    }

    /// styled answers a lexical result in the spelling of the folder it was judged against.
    private static func styled(_ lexical: String, as folder: String) -> String {
        if isUNC(folder) { return "/" + lexical }
        return folder.hasPrefix("/") ? lexical : String(lexical.dropFirst())
    }

    private static func isDrive<S: StringProtocol>(_ component: S) -> Bool {
        component.count == 2 && component.first?.isASCII == true && component.first?.isLetter == true && component.last == ":"
    }

    private static func hasScheme(_ reference: String) -> Bool {
        guard let colon = reference.firstIndex(of: ":") else { return false }
        let scheme = reference[..<colon]
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isLetter || $0.isNumber || "+-.".contains($0) }
    }

    /// strictlyInside is whether `file` lies under `root`, both resolved on this machine, in its own case rule.
    private static func strictlyInside(_ root: String, _ file: String) -> Bool {
        let root = comparable(root, windows: foldsCase), file = comparable(file, windows: foldsCase)
        return file != root && HtmlOverlay.contains(root, file)
    }

    private static func comparable(_ path: String, windows: Bool) -> String { windows ? path.lowercased() : path }

    /// foldsCase is whether this machine names a file in any case: a folder spelled like a drive (`/C:/docs`) is
    /// still case-sensitive on Linux.
    #if os(Windows)
    private static let foldsCase = true
    #else
    private static let foldsCase = false
    #endif

    private static func real(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// html is the document the renderer fills: the markdown as the text of a hidden element, the embedded
    /// pictures as a JSON attribute, and `style`, the app's own stylesheet. Everything authored is HTML-escaped,
    /// never placed inside a script element, and the policy loads nothing but `data:` pictures. The holder is a
    /// `div`: the parser drops a newline right after `<pre>`, which would move a `---` up to the first line.
    /// `links` lets the renderer keep relative links to neighbouring markdown files.
    public static func html(markdown: String, images: Embedded, style: String, links: Bool = false) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let map = (try? encoder.encode(images)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">\
        <style>\(style)</style></head><body>\
        <div id="agterm-markdown" hidden data-images="\(escaped(map))"\(links ? #" data-links="local""# : "")>\(escaped(markdown))</div>\
        <main id="agterm-page"></main></body></html>
        """
    }

    /// escaped walks UTF-8 bytes, not Characters: a quote fused with a combining mark is one Character that would match
    /// no case and pass through. The five escaped characters are ASCII and every byte of a longer scalar is 0x80 or
    /// above, so bytes match exactly the scalars a scalar walk would. `String.UnicodeScalarView.append(contentsOf:)`
    /// rebuilds the whole string on each call, so escaping through it was quadratic; a reserved byte buffer stays linear.
    static func escaped(_ text: String) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "&"): out.append(contentsOf: "&amp;".utf8)
            case UInt8(ascii: "<"): out.append(contentsOf: "&lt;".utf8)
            case UInt8(ascii: ">"): out.append(contentsOf: "&gt;".utf8)
            case UInt8(ascii: "\""): out.append(contentsOf: "&quot;".utf8)
            case UInt8(ascii: "'"): out.append(contentsOf: "&#39;".utf8)
            default: out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
