import AgtermWinKit
import Foundation
import agtermCore

/// ReviewWebBridge is a Mac's ReviewPageBridge on WebView2: it shows a review on the bundled page in a locked page of its
/// own origin, gives the page the reviewed text and every change of the draft, and brings what the user does there to the
/// review's rules. The adapter (`ReviewPageShell`) carries the calls a Mac makes with callAsyncJavaScript as messages.
@MainActor
final class ReviewWebBridge {
    static let unreadable = "The reviewed text cannot be read"

    /// fail shows why the page cannot be drawn; openLink asks before a link opens in the browser; leave closes the page.
    struct Host {
        let fail: @MainActor (String) -> Void
        let openLink: @MainActor (URL) -> Void
        let leave: @MainActor () -> Void
        /// changed redraws what the window shows of the review: its strip and the session's status.
        let changed: @MainActor () -> Void
    }

    private(set) var status = ReviewStatus()
    private(set) var model: ReviewModel?
    /// end lets go of a review this machine keeps.
    var end: (@MainActor (ReviewExit, @escaping @MainActor (ReviewFailure?) -> Void) -> Void)?
    let replica: ReviewReplica?
    let review: UUID
    private let web: WebOverlayPage
    private let host: Host
    private let assets: ReviewPageShell.Assets
    private var source: ReviewSource?
    private(set) var page: ReviewPage?
    private var holdsWhole = true
    private var loads = 0
    private var isFilled = false
    private var isShowing = false
    private var isPushing = false
    private var isLayingOut = false
    private var widened: Set<ReviewAnchor> = []
    private var flushes = 0
    private var flushed = 0
    private var closed = false
    private var parting: Task<String?, Never>?
    private var theme: HtmlOverlayTheme?
    private var nextRequest = 1
    private var calls: [Int: CheckedContinuation<String?, Never>] = [:]
    private var lasts: [Int: CheckedContinuation<Last, Never>] = [:]

    init(_ review: UUID, replica: ReviewReplica?, web: WebOverlayPage, assets: ReviewPageShell.Assets, host: Host) {
        self.review = review
        self.replica = replica
        self.web = web
        self.assets = assets
        self.host = host
        web.onMessage = { [weak self] in self?.hear($0) }
        replica?.saveScreen = { [weak self] in await self?.handOver() }
    }

    // MARK: Loading

    /// load reads the review, unless it is here already, and starts the page over with it.
    func load() {
        loads += 1
        (isFilled, isShowing) = (false, false)
        let load = loads
        Task {
            let found = await read()
            guard load == loads, !closed else { return }
            guard found, let script = assets.script else { return host.fail(Self.unreadable) }
            web.configure(scripts: script, pageScripts: true, blockNetwork: true)
            let shell = Data(ReviewPageShell.shell(style: assets.style).utf8)
            web.loadLocked(host: ReviewPageShell.host(for: review)) { address in
                URL(string: address)?.path == "/" ? ("text/html", shell) : nil
            }
        }
    }

    private func read() async -> Bool {
        if page != nil { return true }
        guard !closed else { return false }
        guard let shown = await ShownReview.read(review, replica: replica, for: self), !closed else { return false }
        if page != nil { return true }
        model?.close()
        let model = ReviewModel(shown.source.review, in: shown.holder)
        self.model = model
        model.onChange = { [weak self] in self?.changed() }
        model.onEnd = { [weak self] exit, done in
            guard let replica = self?.replica else { return self?.end?(exit, done) ?? () }
            Task { done(await replica.exit(exit)) }
        }
        model.onLeave = { [weak self] in self?.host.leave() }
        if replica == nil { ReviewRegistry.shared.setScreen(self, of: review) }
        showStatus()
        guard shown.isReadable else { return false }
        (source, holdsWhole) = (shown.source, replica == nil)
        let document = await Self.document(shown.source, whole: false, around: ReviewPage.anchors(model))
        guard !closed, self.model === model else { return false }
        page = ReviewPage(model, document: document, wholeFits: shown.wholeFits)
        return true
    }

    @concurrent
    private nonisolated static func document(_ source: ReviewSource, whole: Bool, around: Set<ReviewAnchor>) async -> ReviewPageDocument {
        var source = source
        if case .patch(let patch) = source.content, !whole {
            let shown = patch.view(around: Array(around))
            source = ReviewSource(review: source.review, text: shown, content: .patch(ReviewPatch(shown)), pictures: source.pictures, fit: source.fit)
        }
        // a rendered page keeps nothing that would load from another host, and no line moves (ReviewRenderClean)
        if source.review.kind == .html { source = ReviewSource(review: source.review, text: ReviewRenderClean.clean(source.text),
                                                               content: source.content, pictures: source.pictures, fit: source.fit) }
        return ReviewPageDocument(source, strip: true, anchors: around)
    }

    private func layOut() {
        guard let page, let model, !isLayingOut else { return }
        isLayingOut = true
        widened = page.anchors
        let whole = page.whole, around = widened
        Task {
            let isLaid = await layOut(page, model, whole: whole, around: around)
            isLayingOut = false
            if isLaid { widen() }
        }
    }

    private func layOut(_ page: ReviewPage, _ model: ReviewModel, whole: Bool, around: Set<ReviewAnchor>) async -> Bool {
        if let replica, !holdsWhole {
            guard (try? await replica.loadText(whole: whole)) != nil, let read = replica.source else {
                page.whole = false
                model.report("The diff could not be read again")
                return false
            }
            (source, holdsWhole) = (read, whole)
        }
        guard let source else { return false }
        let document = await Self.document(source, whole: whole, around: around)
        guard !closed, self.page === page else { return false }
        if isFilled { await fill(document) } else { page.show(document) }
        return true
    }

    private func widen() {
        if let page, page.isNarrow, page.anchors != widened { layOut() }
    }

    // a tap still on its way names a row of the old layout, so `next` takes over only once the page has drawn it
    private func fill(_ next: ReviewPageDocument? = nil) async {
        guard let page else { return }
        let load = loads, document = next ?? page.document
        isFilled = false
        let failure = await call("load", argument: document.json)
        guard load == loads, !closed else { return }
        if let failure { return host.fail(failure) }
        page.show(document)
        (isFilled, isShowing) = (true, true)
        if let theme { wear(theme) }
        push()
    }

    /// processEnded starts a page over whose browser is gone; one that ends before it shows anything is failed.
    func processEnded() -> Bool {
        guard isShowing else { return false }
        load()
        return true
    }

    // MARK: To the page

    /// call runs adapter call `name` once the ones before it are over, and answers nil when it ran or why it failed. A
    /// page that never answers fails after `callLimit`, longer than the largest text takes to lay out.
    private func call(_ name: String, argument: String? = nil) async -> String? {
        let request = nextRequest
        nextRequest += 1
        return await withCheckedContinuation { continuation in
            calls[request] = continuation
            guard web.post(ReviewPageShell.call(name, argument: argument, request: request)) else {
                calls.removeValue(forKey: request)
                return continuation.resume(returning: "The page could not be given the review")
            }
            Task { [weak self] in
                try? await Task.sleep(for: Self.callLimit)
                self?.calls.removeValue(forKey: request)?.resume(returning: "The page did not answer")
            }
        }
    }

    private static let callLimit = Duration.seconds(60)

    private func tell(_ name: String, argument: String? = nil) {
        guard isFilled else { return }
        web.post(ReviewPageShell.call(name, argument: argument))
    }

    private func showStatus() {
        guard let status = page?.status ?? model?.status, self.status != status else { return }
        self.status = status
        host.changed()
    }

    private func changed() {
        showStatus()
        widen()
        push()
    }

    private func push() {
        guard isFilled, !isPushing else { return }
        isPushing = true
        Task {
            isPushing = false
            guard isFilled, let page else { return }
            tell("state", argument: page.state(flushes: flushed))
        }
    }

    /// wear gives the page the colors of `theme`, now or once it holds the text.
    func wear(_ theme: HtmlOverlayTheme) {
        self.theme = theme
        tell("theme", argument: Self.jsonString(theme.stylesheet(themed: true)))
    }

    private static func jsonString(_ text: String) -> String {
        (try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }

    // MARK: From the page

    private func hear(_ json: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let body = object["agtermReview"] as? [String: Any] else { return }
        switch body["do"] as? String {
        case "done", "failed":
            guard let id = body["id"] as? Int, let call = calls.removeValue(forKey: id) else { return }
            call.resume(returning: body["do"] as? String == "done" ? nil : (body["error"] as? String ?? "the page failed"))
        case "last":
            guard let id = body["id"] as? Int, let waiting = lasts.removeValue(forKey: id) else { return }
            if let editor = body["editor"] as? Int, let text = body["text"] as? String {
                waiting.resume(returning: .text(editor: editor, text))
            } else {
                waiting.resume(returning: .none)
            }
        default:
            if let message = ReviewPageMessage(body) { take(message) }
        }
    }

    private func take(_ message: ReviewPageMessage) {
        if message.action == .ready {
            Task { await fill() }
            return
        }
        guard let page, parting == nil else { return }
        perform(page.take(message))
        if message.action == .shown { return showStatus() }
        if message.action != .typed { push() }
    }

    private func perform(_ step: ReviewPage.Step) {
        switch step {
        case .none: break
        case .unanswered(let keys):
            push()
            tell("unanswered", argument: (try? JSONEncoder().encode(keys)).map { String(decoding: $0, as: UTF8.self) })
        case .whole:
            guard let page, !isLayingOut else { return }
            page.whole.toggle()
            layOut()
        case .open(let url): host.openLink(url)
        // only a folder's review has items on other files, and none opens here yet (#992)
        case .go: break
        }
    }

    // MARK: From the app

    func submit() {
        Task {
            guard await catchUp() else { return model?.report("Not submitted, the page does not answer") ?? () }
            if let page { perform(page.submit()) } else { model?.submit() }
        }
    }

    func later() {
        Task {
            guard await catchUp() else { return model?.report("Not put aside, the page does not answer") ?? () }
            model?.later()
        }
    }

    /// stepBack closes the innermost thing open on the page, and at last the review, which asks first when it holds anything.
    func stepBack() {
        if isFilled { tell("back") } else { cancel() }
    }

    func cancel() {
        if let model { return model.cancel() }
        if ReviewRegistry.shared.entry(review) == nil { host.leave() }
    }

    func saveAgain() { model?.saveAgain(ReviewAnchor()) }

    /// diff is a diff review's layout for the strip's Changes, nil for any other review.
    var diff: ReviewStrip.Diff? {
        guard let page, page.model.review.kind == .diff else { return nil }
        return ReviewStrip.Diff(whole: page.whole, fits: page.wholeFits)
    }

    /// toggleWhole switches a diff between its changed parts and whole files, as the page's `v` does.
    func toggleWhole() { perform(.whole) }

    func toggleNotes() { tell("toggleNotes") }

    func writeFileNote() { tell("fileNote") }

    func showList(_ kind: String) { tell("list", argument: Self.jsonString(kind)) }

    // MARK: Leaving

    private enum Last { case none, text(editor: Int, String), unknown }

    private func catchUp(locking: Bool = true) async -> Bool {
        guard isShowing else { return true }
        flushes += 1
        let flush = flushes, last = await lastText(locking ? flush : 0)
        if case .text(let editor, let text) = last { _ = page?.hear(editor: editor, text: text) }
        flushed = max(flushed, flush)
        push()
        if case .unknown = last { return false }
        return true
    }

    private func lastText(_ flush: Int) async -> Last {
        let request = nextRequest
        nextRequest += 1
        return await withCheckedContinuation { continuation in
            lasts[request] = continuation
            guard web.post(ReviewPageShell.call("last", flush: flush, request: request)) else {
                lasts[request] = nil
                return continuation.resume(returning: .unknown)
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.lasts.removeValue(forKey: request)?.resume(returning: .unknown)
            }
        }
    }

    private func handOver() async -> String? {
        if let parting { return await parting.value }
        return await saveEditor()
    }

    private func leaving() async -> String? {
        if let parting { return await parting.value }
        let parting = Task {
            let problem = await saveEditor()
            if problem != nil, replica == nil { ReviewRegistry.shared.noteLoss(review) }
            return problem
        }
        self.parting = parting
        return await parting.value
    }

    private func saveEditor() async -> String? {
        guard await catchUp() else { return ReviewFlush.lossNotice }
        return model?.handOver()
    }

    /// close takes the last of what was typed, for which `web` lives on until `done`; a page that `saved` it already is not
    /// asked again.
    func close(saved: Bool = false, _ done: @escaping @MainActor () -> Void = {}) {
        guard !closed else { return done() }
        closed = true
        if saved, parting == nil { parting = Task { [weak self] in self?.model?.handOver() } }
        Task {
            _ = await leaving()
            model?.close()
            ReviewRegistry.shared.removeScreen(self, of: review)
            web.onMessage = nil
            for call in calls.values { call.resume(returning: "the page closed") }
            calls = [:]
            done()
        }
    }
}

extension ReviewWebBridge: ReviewScreen {
    var name: String { L10n.t("review.thisPC") }

    func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        model?.store()
        Task {
            let answered = await catchUp(locking: false)
            guard let model else { return done(.saved) }
            if let parting {
                if let problem = await parting.value { return done(.refused(problem)) }
            } else {
                guard answered else { return done(.refused("the page does not answer")) }
                guard model.store() else { return done(.refused(model.problem ?? "the review took no change")) }
            }
            done(ReviewRegistry.shared.saveAgain(review) ? .saved : .unsaved)
        }
    }

    func resume() {}

    func part() async { _ = await leaving() }
}
