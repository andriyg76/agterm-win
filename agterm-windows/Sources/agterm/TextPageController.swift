import AgtermWinKit
import Foundation
import agtermCore

/// TextPageController owns a text page's document: it reads the file (here, or over the origin's page channel for a
/// server page), builds the page, pushes model changes into it, takes its reports back, and follows a log page's file
/// once a second while it is on screen. agterm-linux's `LinuxTextPage`, on WebView2's script channel.
@MainActor
final class TextPageController {
    private let frame: PageOverlayFrame
    private let store: AppStore
    private let sessionID: UUID
    private let pageID: UUID
    private let path: String
    private let line: Int?
    private let assets: PageAssets
    private let channel: ReplicaPageServeClient?
    /// onChange runs after the page wrote the model, so the shell can report it and refresh what shows it.
    var onChange: () -> Void = {}
    /// onScreen says whether the page is shown, which a log follows only while it is.
    var onScreen: () -> Bool = { true }

    private var ready = false
    private var stopped = false
    private var generation = 0
    private var staticText: String?
    private var appliedWrap: Bool?
    private var appliedExpand = false
    private var appliedFollowing: Bool?
    private var searchRevision = -1
    private var typedRevisions = Set<Int>()
    private var searchSelection: (Int, Int)?
    private var stamp: BoundedFile.FileStamp?
    private var snapshot: LogTail.Snapshot?
    private var pauseEpoch = 0
    private var follower: Task<Void, Never>?
    private var reading = false

    init(frame: PageOverlayFrame, store: AppStore, sessionID: UUID, pageID: UUID, path: String, line: Int?,
         assets: PageAssets, channel: ReplicaPageServeClient?) {
        self.frame = frame
        self.store = store
        self.sessionID = sessionID
        self.pageID = pageID
        self.path = path
        self.line = line
        self.assets = assets
        self.channel = channel
        // TextPage.html carries its own CSP; see FilePageContent.pageScripts
        frame.configure(scripts: assets.textScript, pageScripts: true, blockNetwork: false)
        frame.onMessage = { [weak self] json in self?.receive(json) }
    }

    private var overlay: HtmlOverlay? {
        guard let page = store.session(withID: sessionID)?.htmlOverlay, page.id == pageID else { return nil }
        return page
    }

    func stop() {
        stopped = true
        generation += 1
        follower?.cancel()
        follower = nil
    }

    func load(fresh: Bool = true) {
        guard !stopped, let overlay else { return }
        guard !assets.textScript.isEmpty else { return store.failHtmlOverlay(pageID, error: "Text renderer resources are not bundled") }
        Task { await reload(overlay, fresh: fresh) }
    }

    private func reload(_ overlay: HtmlOverlay, fresh: Bool) async {
        let place = ready ? await evaluate("agtermTextNavigation()") : nil
        guard !stopped else { return }
        searchSelection = place?["focused"] as? Bool == true ? (place?["start"] as? Int ?? 0, place?["end"] as? Int ?? 0) : nil
        let search = TextPage.SearchState(query: overlay.textSearch?.query ?? "", revision: overlay.searchRevision,
                                          current: overlay.textSearch?.current ?? 0)
        let anchor = place?["top"] as? Double
        let top = overlay.textExpand != appliedExpand ? place?["line"] as? Int : nil
        appliedExpand = overlay.textExpand
        appliedWrap = overlay.textWrap
        generation += 1
        let mine = generation
        ready = false
        follower?.cancel()
        follower = nil
        appliedFollowing = nil
        searchRevision = -1
        let text: String, log: TextLogState?
        if overlay.textLog != nil {
            let read = try? await readLog(stamp: nil).get()
            guard mine == generation, !stopped else { return }
            stamp = read?.stamp
            if let shown = read?.snapshot { snapshot = shown }
            let report = read?.snapshot.map { TextLogReport(lines: $0.lines, clipped: $0.clipped) }
                ?? TextLogReport(waiting: read == nil, unreadable: read != nil)
            store.setTextLogReport(pageID, report)
            text = snapshot?.text ?? ""
            log = TextLogState(following: self.overlay?.logState?.following ?? false, report: report)
        } else if !fresh, let staticText {
            text = staticText
            log = nil
        } else {
            switch await readText() {
            case .failure(let failure):
                guard mine == generation, !stopped else { return }
                store.failHtmlOverlay(pageID, error: failure.description)
                onChange()
                return
            case .success(let read):
                guard mine == generation, !stopped else { return }
                staticText = read
                text = read
                log = nil
            }
        }
        let language = TextPage.language(forFile: path), line = self.line, style = assets.textStyle
        let wrap = overlay.textWrap, expand = overlay.textExpand
        let html = await Task.detached(priority: .userInitiated) {
            TextPage.html(text: text, language: language, line: line, style: style, log: log, anchor: anchor, search: search,
                          wrap: wrap, expand: expand, top: top)
        }.value
        guard mine == generation, !stopped else { return }
        frame.load(document: html)
    }

    /// apply pushes what the model changed since the page last saw it.
    func apply() {
        guard !stopped, let overlay else { return }
        if ready, appliedExpand != overlay.textExpand { load(fresh: false); return }
        if ready, appliedWrap != overlay.textWrap {
            appliedWrap = overlay.textWrap
            call("agtermTextSetWrap", [overlay.textWrap])
        }
        if ready, searchRevision != overlay.searchRevision {
            searchRevision = overlay.searchRevision
            call("agtermTextSearchSet", [overlay.textSearch?.query ?? "", searchRevision, typedRevisions.contains(searchRevision)])
            typedRevisions = typedRevisions.filter { $0 > searchRevision }
        }
        if ready, overlay.textLog != nil, appliedFollowing != overlay.logState?.following {
            appliedFollowing = overlay.logState?.following
            pauseEpoch += 1
            call("agtermTextSetFollowing", [appliedFollowing ?? false])
        }
        let following = onScreen() && overlay.logState?.following == true
        if !following {
            follower?.cancel()
            follower = nil
        } else if ready, follower == nil, !reading {
            follower = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self?.follower = nil
                await self?.tick()
            }
        }
    }

    private func tick() async {
        guard !stopped, !reading, onScreen(), let overlay, overlay.logState?.following == true, overlay.textLog != nil else { return }
        reading = true
        let mine = generation, epoch = pauseEpoch, oldStamp = stamp, old = snapshot
        let result = await readLog(stamp: oldStamp)
        reading = false
        guard !stopped, mine == generation else { return }
        guard epoch == pauseEpoch, onScreen(), self.overlay?.logState?.following == true else { return apply() }
        switch result {
        case .success(nil):
            break
        case .success(let read?):
            stamp = read.stamp
            if let shown = read.snapshot {
                snapshot = shown
                store.setTextLogReport(pageID, TextLogReport(lines: shown.lines, clipped: shown.clipped))
                let shift = LogShift.shift(from: old, stamp: oldStamp, to: shown, stamp: read.stamp)
                call("agtermTextUpdate", [shown.text, shown.clipped, false, false, TextPage.language(forFile: path) as Any? ?? NSNull(),
                                          ["dropped": shift.dropped, "cut": shift.cut, "replaced": shift.replaced]])
            } else {
                store.setTextLogReport(pageID, TextLogReport(unreadable: true))
                call("agtermTextUpdate", [snapshot?.text ?? "", false, false, true, NSNull(), [String: Int]()])
            }
        case .failure:
            stamp = nil
            store.setTextLogReport(pageID, TextLogReport(waiting: true))
            call("agtermTextUpdate", [snapshot?.text ?? "", false, true, false, NSNull(), [String: Int]()])
        }
        apply()
    }

    private func receive(_ json: String) {
        guard !stopped, let body = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return }
        if body["ready"] as? Bool == true {
            ready = true
            apply()
            if let (start, end) = searchSelection { call("agtermTextRestoreSearch", [start, end]) }
            searchSelection = nil
            return
        }
        if let wrap = body["wrap"] as? Bool { store.setTextWrap(pageID, wrapped: wrap) }
        if let expand = body["expand"] as? Bool { store.setTextExpand(pageID, expanded: expand) }
        if let report = body["files"] as? [String: Any] { takeFiles(report) }
        if let query = body["search"] as? String, let revision = store.setTextSearch(pageID, query: query) {
            typedRevisions.insert(revision)
        }
        if let report = body["report"] as? [String: Any], let revision = report["revision"] as? Int,
           let query = report["query"] as? String, let matches = report["matches"] as? Int, let current = report["current"] as? Int {
            store.setTextSearchReport(pageID, revision: revision, query: query, matches: matches, current: current)
        }
        if let report = body["changes"] as? [String: Any], let count = report["count"] as? Int, let current = report["current"] as? Int {
            store.setTextChangesReport(pageID, changes: TextChanges(count: count, current: current))
        }
        if let following = body["following"] as? Bool { store.setTextLogFollowing(pageID, following: following) }
        apply()
        onChange()
    }

    /// step moves the search or the change cursor and records what the page reports; nil before the page is ready.
    func step(forward: Bool, changes: Bool) async -> [String: Any]? {
        guard ready, let overlay else { return nil }
        let args: [Any] = changes ? [forward] : [forward, overlay.textSearch?.query ?? "", overlay.searchRevision]
        let result = await evaluate(expression(changes ? "agtermTextChangeStep" : "agtermTextSearchStep", args))
        if let result, let current = result["current"] as? Int {
            if changes, let count = result["count"] as? Int {
                store.setTextChangesReport(pageID, changes: TextChanges(count: count, current: current))
            } else if let count = result["matches"] as? Int {
                store.setTextSearchReport(pageID, revision: overlay.searchRevision, query: overlay.textSearch?.query ?? "",
                                          matches: count, current: current)
            }
        }
        return result
    }

    func goFile(_ target: String) async -> [String: Any]? {
        guard ready else { return nil }
        let result = await evaluate(expression("agtermTextFileGo", [target]))
        if let result { takeFiles(result) }
        return result
    }

    private func takeFiles(_ report: [String: Any]) {
        guard let count = report["count"] as? Int, let current = report["current"] as? Int, let path = report["path"] as? String else { return }
        store.setTextFilesReport(pageID, files: TextFiles(count: count, current: current, path: path))
    }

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

    private func expression(_ name: String, _ args: [Any]) -> String {
        let json = (try? JSONSerialization.data(withJSONObject: args)) ?? Data("[]".utf8)
        return "\(name)(...\(String(decoding: json, as: UTF8.self)))"
    }

    private func call(_ name: String, _ args: [Any]) {
        let source = expression(name, args)
        Task { _ = await frame.execute(source) }
    }

    private func evaluate(_ source: String) async -> [String: Any]? {
        guard let json = await frame.execute(source) else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }
}
