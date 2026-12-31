import AgtermWinKit
import Foundation
import agtermCore

/// NativeTextController is `TextPageController` for the native page (#862): it reads the file, here or over the origin's
/// page channel for a server page, and shows it in a `NativeTextPage`.
@MainActor
final class NativeTextController: NativePageDriver {
    private let page: NativeTextPage
    private let store: AppStore
    private let sessionID: UUID
    private let pageID: UUID
    private let path: String
    private let line: Int?
    private let channel: ReplicaPageServeClient?
    /// onChange runs after the page wrote the model, so the shell can report it and refresh what shows it.
    var onChange: () -> Void = {}
    /// onScreen says whether the page is shown, which a log follows only while it is.
    var onScreen: () -> Bool = { true }

    private var stopped = false
    private var generation = 0
    private var shown: StyledText?
    /// raw is the file's text as read, which a toggle of Expand lays out again without reading the file
    private var raw: String?
    private var appliedExpand = false
    /// loadingRest is true while a long file shows its head and the whole is still being parsed
    private var loadingRest = false
    /// timing is when the load being shown started, for the log's first-screen and whole-text times (#862)
    private var timing: ContinuousClock.Instant?
    private var timed: [String] = []
    private var text: NSString = ""
    /// the search the page shows: the model's query at `searchRevision`, and its matches in `text`
    private var matches = TextMatches(query: "", in: "")
    private var searchRevision = -1
    private var appliedWrap = false
    /// a log's follower: the file's stamp at the last read, and the tick that reads it again while it follows
    private var stamp: BoundedFile.FileStamp?
    private var snapshot: LogTail.Snapshot?
    private var follower: Task<Void, Never>?
    private var reading = false

    init(page: NativeTextPage, store: AppStore, sessionID: UUID, pageID: UUID, path: String, line: Int?,
         channel: ReplicaPageServeClient?) {
        self.page = page
        self.store = store
        self.sessionID = sessionID
        self.pageID = pageID
        self.path = path
        self.line = line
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
        page.onWrap = { [weak self] in self?.toggleWrap() }
        page.onExpand = { [weak self] in self?.toggleExpand() }
        page.onPainted = { [weak self] in self?.reportTime("first screen") }
        page.onLoaded = { [weak self] in
            // a long file's head is in long before its whole text is
            guard let self, !self.loadingRest else { return }
            self.reportTime("whole text")
        }
        page.onCharacter = { [weak self] in self?.key($0) }
        page.onFollow = { [weak self] in self?.setFollowing(!(self?.overlay?.logState?.following ?? true)) }
        page.onScrolled = { [weak self] in self?.setFollowing($0) }
    }

    private var overlay: HtmlOverlay? {
        guard let page = store.session(withID: sessionID)?.htmlOverlay, page.id == pageID else { return nil }
        return page
    }

    func load(fresh: Bool) {
        guard !stopped, let overlay else { return }
        generation += 1
        let mine = generation
        Task { await reload(overlay, fresh: fresh, mine: mine) }
    }

    private func reload(_ overlay: HtmlOverlay, fresh: Bool, mine: Int) async {
        let started = ContinuousClock.now
        timed = []
        let raw: String
        if !fresh, let kept = self.raw {
            raw = kept
        } else {
            if overlay.textLog != nil {
                let read = try? await readLog(stamp: nil).get()
                guard mine == generation, !stopped else { return }
                stamp = read?.stamp
                snapshot = read?.snapshot
                let report = read?.snapshot.map { TextLogReport(lines: $0.lines, clipped: $0.clipped) }
                    ?? TextLogReport(waiting: read == nil, unreadable: read != nil)
                store.setTextLogReport(pageID, report)
                raw = read?.snapshot?.text ?? ""
            } else {
                switch await readText() {
                case .failure(let failure):
                    guard mine == generation, !stopped else { return }
                    page.fail(failure.description)
                    onChange()
                    return
                case .success(let read):
                    guard mine == generation, !stopped else { return }
                    page.fail(nil)
                    raw = read
                }
            }
        }
        self.raw = raw
        mark("read", since: started)
        // an expanded JSON Lines, CSV or TSV page shows its records laid out, numbered by the file line each starts
        let expand = overlay.textLog == nil && overlay.textExpand && TextPage.isExpandable(file: path)
        let language = TextPage.language(forFile: path)
        let expandCaption = overlay.textLog == nil && TextPage.isExpandable(file: path)
            ? (TextPage.isTable(file: path) ? L10n.t(overlay.textExpand ? "textPage.columnsOn" : "textPage.columnsOff")
                : L10n.t(overlay.textExpand ? "textPage.expandOn" : "textPage.expandOff")) : nil
        // a long static file shows its head before the whole is parsed, so the first screen waits for 64K characters and
        // not for every SGR code in 4 MB; the rest is appended when the whole parse ends (#862)
        var partial = false
        if !expand, overlay.textLog == nil, let head = Self.head(of: raw, line: line) {
            let headStyled = await Task.detached(priority: .userInitiated) { StyledText.parse(head) }.value
            guard mine == generation, !stopped else { return }
            mark("head parsed", since: started)
            timing = started
            partial = true
            loadingRest = true
            appliedExpand = overlay.textExpand
            shown = headStyled
            text = headStyled.plain as NSString
            page.show(headStyled.plain, gutter: true, line: line)
            page.style(headStyled.runs, text: headStyled.plain, language: nil)
            page.expandBar(expandCaption)
            appliedWrap = false
            searchRevision = -1
            apply()
            onChange()
        }
        let (styled, starts) = await Task.detached(priority: .userInitiated) { () -> (StyledText, [Int]?) in
            if expand, let laid = TextPage.expanded(raw, language: language) { return (StyledText.parse(laid.text), laid.starts) }
            return (StyledText.parse(raw), nil)
        }.value
        guard mine == generation, !stopped else { return }
        mark("parsed", since: started)
        if partial {
            // the head is a prefix of the whole, line for line, so the page only appends
            loadingRest = false
            shown = styled
            text = styled.plain as NSString
            page.update(styled.plain, shift: LogShift.Shift())
            page.style(styled.runs, text: styled.plain, language: TextPage.grammar(forFile: path))
            searchRevision = -1
            apply()
            mark("set", since: started)
            onChange()
            return
        }
        timing = started
        appliedExpand = overlay.textExpand
        shown = styled
        text = styled.plain as NSString
        var target = overlay.textLog == nil ? line : nil
        if let starts, let line = target { target = line >= 1 && line <= starts.count ? starts[line - 1] + 1 : line }
        // text.js numbers a static page; a followed tail has no gutter, its lines being a window onto the file
        page.show(styled.plain, gutter: overlay.textLog == nil, line: target)
        if let starts { page.numbers(starts) }
        // text.js pins a table's header row once it has rows under it
        page.header(starts != nil && TextPage.isTable(file: path) && (starts?.last ?? 0) > 1)
        page.style(styled.runs, text: styled.plain, language: overlay.textLog == nil ? TextPage.grammar(forFile: path) : nil)
        page.expandBar(expandCaption)
        appliedWrap = false
        searchRevision = -1
        apply()
        mark("set", since: started)
        onChange()
    }

    /// apply pushes what the model changed since the page last showed it: Wrap and the search.
    func apply() {
        guard !stopped, let overlay else { return }
        if shown != nil, appliedExpand != overlay.textExpand {
            appliedExpand = overlay.textExpand
            return load(fresh: false)
        }
        if appliedWrap != overlay.textWrap {
            appliedWrap = overlay.textWrap
            page.setWrap(appliedWrap)
        }
        if searchRevision != overlay.searchRevision {
            searchRevision = overlay.searchRevision
            let query = overlay.textSearch?.query ?? ""
            page.setQuery(query)
            run(query, move: true)
        }
        if overlay.textLog != nil {
            page.logBar(following: overlay.logState?.following == true, report: overlay.logState?.report)
        }
        drawBar()
        follow()
    }

    /// follow reads a following log again a second after its last read, while the page is shown.
    private func follow() {
        guard let overlay, overlay.textLog != nil, onScreen(), overlay.logState?.following == true else {
            follower?.cancel()
            follower = nil
            return
        }
        guard follower == nil, !reading else { return }
        follower = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.follower = nil
            await self?.tick()
        }
    }

    private func tick() async {
        guard !stopped, !reading, overlay?.logState?.following == true else { return }
        reading = true
        let mine = generation, oldStamp = stamp, old = snapshot
        let result = await readLog(stamp: oldStamp)
        reading = false
        guard !stopped, mine == generation else { return }
        switch result {
        case .success(nil):
            break
        case .success(let read?):
            stamp = read.stamp
            if let shown = read.snapshot {
                snapshot = shown
                let shift = LogShift.shift(from: old, stamp: oldStamp, to: shown, stamp: read.stamp)
                store.setTextLogReport(pageID, TextLogReport(lines: shown.lines, clipped: shown.clipped))
                let raw = shown.text
                let styled = await Task.detached(priority: .utility) { StyledText.parse(raw) }.value
                guard !stopped, mine == generation else { return }
                self.shown = styled
                text = styled.plain as NSString
                page.update(styled.plain, shift: shift)
                page.style(styled.runs, text: styled.plain, language: nil)
                rerun()
            } else {
                store.setTextLogReport(pageID, TextLogReport(unreadable: true))
            }
        case .failure:
            stamp = nil
            store.setTextLogReport(pageID, TextLogReport(waiting: true))
        }
        apply()
        onChange()
    }

    /// rerun finds the query again in a log's new text, keeping the current match's place in the list when it can.
    private func rerun() {
        guard !matches.query.isEmpty else { return }
        let current = matches.current
        matches = TextMatches(query: matches.query, in: text)
        if !matches.matches.isEmpty { matches.current = min(current ?? 0, matches.matches.count - 1) }
        show(move: false)
    }

    private func setFollowing(_ following: Bool) {
        guard overlay?.textLog != nil, overlay?.logState?.following != following else { return }
        store.setTextLogFollowing(pageID, following: following)
        apply()
        onChange()
    }

    /// typed takes a query from the page's field into the model, which then answers with its revision.
    private func typed(_ query: String) {
        guard let revision = store.setTextSearch(pageID, query: query) else { return }
        searchRevision = revision
        run(overlay?.textSearch?.query ?? query, move: true)
        drawBar()
        onChange()
    }

    /// run finds `query` and makes current the first match at or below the view's top, as text.js's pick does.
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
        page.bar(wrapped: appliedWrap, query: matches.query, matches: matches.matches.count, current: matches.current.map { $0 + 1 } ?? 0)
    }

    /// clearSearch empties an open search for Esc, false when none is open.
    func clearSearch() -> Bool {
        guard !matches.query.isEmpty else { return false }
        // text.js empties the field too; typed("") alone leaves the typed query showing, as an echo of typing
        page.setQuery("")
        typed("")
        return true
    }

    /// headUnits is how much of a long file shows before the whole is parsed: a few screens, a few milliseconds' parse
    private static let headUnits = 65_536

    /// head is the first lines of `raw`, about `headUnits` UTF-16 units ending at a line's end, or nil for a file short
    /// enough to show whole or a `--line` target past the head
    private static func head(of raw: String, line: Int?) -> String? {
        let units = raw.utf16
        guard units.count > headUnits * 4 else { return nil }
        var end = units.index(units.startIndex, offsetBy: headUnits)
        guard let newline = units[end...].firstIndex(of: 0x0A) else { return nil }
        end = units.index(after: newline)
        let head = String(raw[..<end])
        if let line, line > head.utf8.reduce(0, { $0 + ($1 == 0x0A ? 1 : 0) }) { return nil }
        return head
    }

    private func mark(_ step: String, since started: ContinuousClock.Instant) {
        timed.append("\(step) \(Self.milliseconds(ContinuousClock.now - started))")
    }

    // the page's load times go to the log once it has drawn and has its whole text: read, parse, set, first screen, whole text in ms
    private func reportTime(_ step: String) {
        guard let timing else { return }
        timed.append("\(step) \(Self.milliseconds(ContinuousClock.now - timing))")
        // a short text is all in before its first paint, so the line waits for both
        guard timed.contains(where: { $0.hasPrefix("first screen") }), timed.contains(where: { $0.hasPrefix("whole text") }) else { return }
        self.timing = nil
        log(.debug, "native text page \((path as NSString).lastPathComponent): \(text.length) characters; ms: \(timed.joined(separator: ", "))")
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    private func toggleExpand() {
        guard let overlay, overlay.textLog == nil, TextPage.isExpandable(file: path) else { return }
        store.setTextExpand(pageID, expanded: !overlay.textExpand)
        apply()
        onChange()
    }

    private func toggleWrap() {
        store.setTextWrap(pageID, wrapped: !appliedWrap)
        apply()
        onChange()
    }

    /// key is a bare page key text.js reads by character; `/` the native page handles itself.
    private func key(_ character: Character) {
        switch character {
        case "n" where !matches.query.isEmpty: jump(forward: true)
        case "N" where !matches.query.isEmpty: jump(forward: false)
        case "w": toggleWrap()
        case "e": toggleExpand()
        case "F" where overlay?.textLog != nil: setFollowing(!(overlay?.logState?.following ?? true))
        case "G" where overlay?.textLog != nil: setFollowing(true)
        case "g" where overlay?.textLog != nil:
            setFollowing(false)
            page.toTop()
        default: break
        }
    }

    func stop() {
        stopped = true
        generation += 1
        follower?.cancel()
        follower = nil
    }

    func step(forward: Bool) async -> TextPageStep? {
        apply()
        jump(forward: forward)
        return TextPageStep(count: matches.matches.count, current: matches.current.map { $0 + 1 } ?? 0)
    }
    func stepChange(forward: Bool) async -> TextPageStep? { nil }
    func goFile(_ target: String) async -> TextPageStep? { nil }
    func hideSearch() { page.blurSearch() }

    private func readText() async -> Result<String, TextProbe.Failure> {
        let path = self.path
        guard let channel else { return await Task.detached(priority: .userInitiated) { TextProbe.load(path: path) }.value }
        guard let fetched = try? await channel.fetch(path: path) else { return .failure(.unreadable(path)) }
        return TextProbe.text(fetched.data, path: path)
    }

    private func readLog(stamp: BoundedFile.FileStamp?) async -> Result<TextProbe.LogRead?, TextProbe.Failure> {
        let path = self.path, tail = overlay?.textLog?.tail ?? TextPage.defaultTail
        guard let channel else {
            return await Task.detached(priority: .utility) { TextProbe.loadLog(path: path, tail: tail, unchangedFrom: stamp) }.value
        }
        do {
            return .success(try await channel.logTail(unchangedFrom: stamp).map { TextProbe.LogRead($0, tail: tail) })
        } catch {
            return .failure(.unreadable(path))
        }
    }
}
