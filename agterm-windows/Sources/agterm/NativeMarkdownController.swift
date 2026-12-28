import AgtermWinKit
import Foundation
import agtermCore

/// NativeMarkdownController is `TextPageController`'s markdown mode for the native page (#862 step 2): it reads the
/// file and its pictures, here or over the origin's page channel, lays it out as `MarkdownRTF` and drives the page's
/// Find.
@MainActor
final class NativeMarkdownController: NativePageDriver {
    private let page: NativeTextPage
    private let store: AppStore
    private let sessionID: UUID
    private let pageID: UUID
    private let path: String
    private let channel: ReplicaPageServeClient?
    var onChange: () -> Void = {}
    /// openHeadings lists the headings in the window's palette, the current one highlighted; `go` takes the one picked,
    /// `done` gets the keys back when the palette closes without a pick
    var openHeadings: ((_ titles: [String], _ current: Int, _ go: @escaping (Int) -> Void, _ done: @escaping () -> Void) -> Void)?

    private var stopped = false
    private var generation = 0
    /// read is the file and its pictures as read, which a theme change lays out again without reading them
    private var read: (markdown: String, pictures: MarkdownPage.Embedded)?
    private var timing: ContinuousClock.Instant?
    private var timed: [String] = []
    private var text: NSString = ""
    private var matches = TextMatches(query: "", in: "")
    private var searchRevision = -1
    /// the shown document's headings, and where each starts in `text`
    private var headings: [MarkdownRTF.Heading] = []
    private var headingStarts: [Int] = []
    private var links: [String] = []
    private var prompting = false
    /// the heading the Headings button shows, from 0; a pick holds it while the view stays at `pinned`
    private var currentHeading = 0
    private var pinned: Int?
    /// the column width the shown document was laid out for, and a pending layout for a new one
    private var laidWidth = 0.0
    private var relayout: Task<Void, Never>?

    init(page: NativeTextPage, store: AppStore, sessionID: UUID, pageID: UUID, path: String, channel: ReplicaPageServeClient?) {
        self.page = page
        self.store = store
        self.sessionID = sessionID
        self.pageID = pageID
        self.path = path
        self.channel = channel
        page.controller = self
        page.name((path as NSString).lastPathComponent)
        page.onQuery = { [weak self] in self?.typed($0) }
        page.onStep = { [weak self] in self?.jump(forward: $0) }
        page.onClear = { [weak self] in
            self?.page.setQuery("")
            self?.typed("")
            self?.page.blurSearch()
        }
        page.onCharacter = { [weak self] in self?.key($0) }
        page.onTheme = { [weak self] in self?.load(fresh: false) }
        page.onLink = { [weak self] in
            guard let self, links.indices.contains($0) else { return }
            follow(links[$0])
        }
        page.onHeadings = { [weak self] in self?.listHeadings() }
        page.onMoved = { [weak self] in self?.moved(to: $0) }
        page.onColumn = { [weak self] in self?.columnChanged() }
        page.onPainted = { [weak self] in self?.reportTime("first screen") }
    }

    private var overlay: HtmlOverlay? {
        guard let page = store.session(withID: sessionID)?.htmlOverlay, page.id == pageID else { return nil }
        return page
    }

    func load(fresh: Bool) {
        guard !stopped, overlay != nil else { return }
        generation += 1
        let mine = generation
        Task { await reload(fresh: fresh, mine: mine) }
    }

    private func reload(fresh: Bool, mine: Int) async {
        let started = ContinuousClock.now
        timed = []
        let source: (markdown: String, pictures: MarkdownPage.Embedded)
        if !fresh, let read {
            source = read
        } else {
            switch await readMarkdown() {
            case .failure(let failure):
                guard mine == generation, !stopped else { return }
                page.fail(failure.description)
                onChange()
                return
            case .success(let fetched):
                guard mine == generation, !stopped else { return }
                page.fail(nil)
                source = fetched
            }
        }
        read = source
        mark("read", since: started)
        let colors = MarkdownRTF.Colors(theme: page.currentTheme), mono = page.mono
        let width = page.column > 50 ? page.column : 916
        laidWidth = width
        // a new layout keeps the reader's place: the text is the same whatever the width
        let place = text.length > 0 ? page.firstInView : 0
        // a picture that does not go in is laid out again as its alt text, as one left out is: its place cannot take
        // that text without moving every offset read at load
        var leftOut = Set<Int>()
        var document: MarkdownRTF.Document
        repeat {
            let images = source.pictures.references.filter { !leftOut.contains($0.value) }
            document = await Task.detached(priority: .userInitiated) { () -> MarkdownRTF.Document in
                var sizes: [Int: (width: Int, height: Int)] = [:]
                for (index, uri) in source.pictures.uris.enumerated() {
                    if let data = Self.data(uri), let size = ImageHeader.size(data) { sizes[index] = size }
                }
                return MarkdownRTF.document(source.markdown, colors: colors, mono: mono, width: width, images: images, sizes: sizes)
            }.value
            guard mine == generation, !stopped else { return }
            mark("laid out", since: started)
            timing = started
            page.showMarkdown(document.rtf, decor: colors.decor)
            mark("set", since: started)
            var failed = Set<Int>()
            // last first: a picture changes nothing before it, so the next one's place, read at load, still holds
            for (ordinal, index) in document.images.enumerated().reversed() where index < source.pictures.uris.count {
                if let data = Self.data(source.pictures.uris[index]),
                   page.picture(ordinal, data: data, widest: document.width, alt: document.alts[ordinal]) { continue }
                log("native markdown page \(URL(fileURLWithPath: path).lastPathComponent): picture \(ordinal) did not go in")
                failed.insert(index)
            }
            if failed.isEmpty || !leftOut.isEmpty { break }
            leftOut = failed
        } while true
        if !document.images.isEmpty { mark("pictures", since: started) }
        text = page.documentText as NSString
        if place > 0 { page.scroll(to: place) }
        headings = document.headings
        links = document.links
        let marked = page.headingStarts
        headingStarts = marked.count == document.headings.count ? marked : Self.starts(of: document.headings, in: text)
        currentHeading = min(currentHeading, max(headings.count - 1, 0))
        pinned = nil
        drawHeadings()
        searchRevision = -1
        apply()
        onChange()
    }

    /// starts finds each heading's paragraph in `text`, in order, should the page's marks not count the same headings.
    private static func starts(of headings: [MarkdownRTF.Heading], in text: NSString) -> [Int] {
        var from = 0
        return headings.map { heading in
            var found = NSRange(location: NSNotFound, length: 0)
            var search = NSRange(location: from, length: max(text.length - from, 0))
            while search.length > 0 {
                let range = text.range(of: heading.title, options: [], range: search)
                guard range.location != NSNotFound else { break }
                if range.location == 0 || [0x0D, 0x0B, 0x0A].contains(text.character(at: range.location - 1)) {
                    found = range
                    break
                }
                search = NSRange(location: range.location + 1, length: text.length - range.location - 1)
            }
            guard found.location != NSNotFound else { return -1 }
            from = found.location + found.length
            return found.location
        }
    }

    /// columnChanged lays the document out again for a new column width, once a resize or zoom settles.
    private func columnChanged() {
        relayout?.cancel()
        relayout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, read != nil, abs(page.column - laidWidth) > 1 else { return }
            load(fresh: false)
        }
    }

    /// moved follows the view as text.js's track does: the heading shown is the last that starts at or above the
    /// view's first character, unless a pick holds the view where it left it.
    private func moved(to offset: Int) {
        if let pinned, pinned == offset { return }
        pinned = nil
        var index = 0
        for (at, start) in headingStarts.enumerated() where start >= 0 && start <= offset { index = at }
        guard index != currentHeading else { return }
        currentHeading = index
        drawHeadings()
    }

    private func drawHeadings() {
        guard headings.indices.contains(currentHeading) else {
            page.headingsBar(name: "", place: "")
            store.setTextFilesReport(pageID, files: nil)
            return
        }
        let title = headings[currentHeading].title
        page.headingsBar(name: title, place: "\(currentHeading + 1)/\(headings.count)")
        store.setTextFilesReport(pageID, files: TextFiles(count: headings.count, current: currentHeading + 1, path: title))
    }

    /// go scrolls heading `index` to the top of the view and holds the button on it.
    private func go(_ index: Int) {
        guard headings.indices.contains(index) else { return }
        if headingStarts[index] >= 0 { page.scroll(to: headingStarts[index]) }
        pinned = page.firstInView
        currentHeading = index
        drawHeadings()
    }

    private func listHeadings() {
        guard !headings.isEmpty, let openHeadings else { return }
        openHeadings(headings.map(\.title), currentHeading, { [weak self] index in
            self?.go(index)
            self?.page.focus()
        }, { [weak self] in self?.page.focus() })
    }

    /// follow answers a clicked link as render.js's page does: a fragment scrolls to its heading, a web link asks first
    private func follow(_ address: String) {
        if address.hasPrefix("#") {
            let slug = String(address.dropFirst()).removingPercentEncoding ?? String(address.dropFirst())
            // as the Headings list goes: the heading becomes the current one even when it is already in view
            if let index = headings.firstIndex(where: { $0.slug == slug }) { go(index) }
            return
        }
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), !prompting else { return }
        prompting = true
        AppDialogs.present(PageNewWindow(url: url, userActivated: true).prompt, owner: page.owner) { [weak self] answer in
            self?.prompting = false
            if answer.buttonID == PageNewWindow.open { NativeTerminal.openInBrowser(url.absoluteString) }
        }
    }

    /// data is a page picture's bytes from the data URI the embedding made of it.
    nonisolated private static func data(_ uri: String) -> Data? {
        guard let comma = uri.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }

    private func readMarkdown() async -> Result<(markdown: String, pictures: MarkdownPage.Embedded), PageFailure> {
        let path = self.path
        guard let channel else {
            return await Task.detached(priority: .userInitiated) {
                FilePageContent.readMarkdown(path: path).map {
                    (markdown: $0, pictures: FilePageContent.markdownPictures($0, folder: URL(fileURLWithPath: path).deletingLastPathComponent().path))
                }
            }.value
        }
        guard let fetched = try? await channel.fetch(path: path), let markdown = String(data: fetched.data, encoding: .utf8) else {
            return .failure(PageFailure("unreadable markdown file: \(path)"))
        }
        // pictures come over the page channel as the WebView2 page's do; the origin judges each
        let pictures = await FilePageContent.remoteMarkdownPictures(markdown, path: path) { try? await channel.fetch(path: $0).data }
        return .success((markdown: markdown, pictures: pictures))
    }

    func apply() {
        guard !stopped, let overlay else { return }
        if searchRevision != overlay.searchRevision {
            searchRevision = overlay.searchRevision
            let query = overlay.textSearch?.query ?? ""
            page.setQuery(query)
            run(query, move: true)
        }
        drawBar()
    }

    private func typed(_ query: String) {
        guard let revision = store.setTextSearch(pageID, query: query) else { return }
        searchRevision = revision
        run(overlay?.textSearch?.query ?? query, move: true)
        drawBar()
        onChange()
    }

    private func run(_ query: String, move: Bool) {
        matches = TextMatches(query: query, in: text)
        if !matches.matches.isEmpty {
            let first = matches.firstMatch(atOrAfter: page.topOffset)
            matches.current = first < matches.matches.count ? first : 0
        }
        show(move: move)
    }

    private func jump(forward: Bool) {
        guard let current = matches.current, !matches.matches.isEmpty else { return }
        let count = matches.matches.count
        matches.current = (current + (forward ? 1 : count - 1)) % count
        show(move: true)
    }

    private func show(move: Bool) {
        page.marks(matches.matches, current: matches.current)
        if move, let current = matches.current { page.reveal(matches.matches[current]) }
        if !matches.query.isEmpty {
            store.setTextSearchReport(pageID, revision: searchRevision, query: matches.query, matches: matches.matches.count,
                                      current: matches.current.map { $0 + 1 } ?? 0)
        }
        drawBar()
    }

    private func drawBar() {
        page.bar(wrapped: false, query: matches.query, matches: matches.matches.count, current: matches.current.map { $0 + 1 } ?? 0)
    }

    func clearSearch() -> Bool {
        guard !matches.query.isEmpty else { return false }
        page.setQuery("")
        typed("")
        return true
    }

    private func key(_ character: Character) {
        switch character {
        case "n" where !matches.query.isEmpty: jump(forward: true)
        case "N" where !matches.query.isEmpty: jump(forward: false)
        case "f": listHeadings()
        default: break
        }
    }

    private func mark(_ step: String, since started: ContinuousClock.Instant) {
        timed.append("\(step) \(Self.milliseconds(ContinuousClock.now - started))")
    }

    private func reportTime(_ step: String) {
        guard let timing else { return }
        self.timing = nil
        timed.append("\(step) \(Self.milliseconds(ContinuousClock.now - timing))")
        log(.debug, "native markdown page \((path as NSString).lastPathComponent): \(text.length) characters; ms: \(timed.joined(separator: ", "))")
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    func stop() {
        stopped = true
        generation += 1
        relayout?.cancel()
    }

    func step(forward: Bool) async -> TextPageStep? {
        apply()
        jump(forward: forward)
        return TextPageStep(count: matches.matches.count, current: matches.current.map { $0 + 1 } ?? 0)
    }
    func stepChange(forward: Bool) async -> TextPageStep? { nil }
    /// goFile shows a heading, by its place from 1 or its title, as text.js's goTo does.
    func goFile(_ target: String) async -> TextPageStep? {
        let index = Int(target).map { $0 - 1 } ?? headings.firstIndex { $0.title == target } ?? -1
        guard headings.indices.contains(index) else { return nil }
        go(index)
        return TextPageStep(count: headings.count, current: index + 1, path: headings[index].title)
    }
    func hideSearch() { page.blurSearch() }
}
