import Foundation
import agtermCore

/// TextPageStep is what a text page reports after a search, change or file step: `current` of `count`, and the file a
/// diff page shows.
public struct TextPageStep: Equatable, Sendable {
    public let count: Int
    public let current: Int
    public let path: String?

    public init(count: Int, current: Int, path: String? = nil) {
        self.count = count
        self.current = current
        self.path = path
    }
}

/// The `session.overlay.search|follow|changes|files|wrap|expand` surface for a text page this viewer shows, local or a
/// server's, in the Mac's wording and reply shapes.
extension NativeControl {
    static func textPage(_ request: ControlRequest, host: NativeControlHost) async -> ControlResponse {
        if request.args?.pane != nil { return failure(NativeOverlay.paneRefusal) }
        let action: TextPageAction
        switch textAction(request) {
        case .failure(let refusal): return failure(refusal.description)
        case .success(let parsed): action = parsed
        }
        switch resolve(request.target, host: host) {
        case .failure(let refusal): return failure(refusal.message)
        case .success(let id): return await runTextAction(action, session: id, host: host)
        }
    }

    /// textAction parses a text page command, as agterm-linux's dispatcher does.
    public static func textAction(_ request: ControlRequest) -> Result<TextPageAction, PageFailure> {
        let args = request.args
        switch request.cmd {
        case .sessionOverlayFollow, .sessionOverlayWrap, .sessionOverlayExpand:
            let name = request.cmd == .sessionOverlayFollow ? "follow" : request.cmd == .sessionOverlayWrap ? "wrap" : "expand"
            guard let mode = ControlToggleMode.parse(args?.mode) else {
                return .failure(PageFailure("invalid overlay \(name) mode: \(args?.mode ?? "toggle")"))
            }
            return .success(name == "follow" ? .follow(mode) : name == "wrap" ? .wrap(mode) : .expand(mode))
        case .sessionOverlayFiles:
            guard let file = args?.to, !file.isEmpty else { return .failure(PageFailure("session.overlay.files requires to, a file number or path")) }
            return .success(.files(file))
        case .sessionOverlayChanges:
            guard let direction = args?.to else { return .failure(PageFailure("session.overlay.changes requires to next or prev")) }
            guard ["next", "prev"].contains(direction) else { return .failure(PageFailure("invalid overlay changes direction: \(direction)")) }
            return .success(.changes(forward: direction == "next"))
        default:
            switch (args?.text, args?.to) {
            case (nil, nil): return .failure(PageFailure(OverlayHtmlError.searchRequest))
            case (.some, .some): return .failure(PageFailure(OverlayHtmlError.searchTextWithStep))
            case (let text?, nil):
                guard !text.isEmpty else { return .failure(PageFailure("session.overlay.search: text must not be empty")) }
                return .success(.search(.query(text)))
            case (nil, let to?):
                switch to {
                case "next": return .success(.search(.next))
                case "prev": return .success(.search(.previous))
                case "close": return .success(.search(.close))
                default: return .failure(PageFailure("invalid overlay search direction: \(to)"))
                }
            }
        }
    }

    /// runTextAction applies `action` to session `id`'s text page in whichever store holds it, a server page's included,
    /// then has the page catch up.
    public static func runTextAction(_ action: TextPageAction, session id: UUID, host: NativeControlHost) async -> ControlResponse {
        guard let store = host.textPageStore(id) else { return failure("no such session: \(id.uuidString)") }
        let reply = await textReply(action, session: id, store: store, host: host)
        host.textPageChanged(id)
        return reply
    }

    private static func textReply(_ action: TextPageAction, session id: UUID, store: AppStore,
                                  host: NativeControlHost) async -> ControlResponse {
        func answer(_ text: String) -> ControlResponse { ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: text)) }
        switch action {
        case .follow(let mode):
            switch store.setTextLogFollowing(id, pane: nil, mode: mode) {
            case .failure(let failure): return Self.failure(failure.message)
            case .success(let value): return answer(value ? "following" : "paused")
            }
        case .wrap(let mode):
            switch store.setTextWrap(id, pane: nil, mode: mode) {
            case .failure(let failure): return Self.failure(failure.message)
            case .success(let value): return answer(value ? "wrapped" : "unwrapped")
            }
        case .expand(let mode):
            switch store.setTextExpand(id, pane: nil, mode: mode) {
            case .failure(let failure): return Self.failure(failure.message)
            case .success(let value): return answer(value ? "expanded" : "collapsed")
            }
        case .search(let request):
            let page: HtmlOverlay
            switch store.textSearchPage(id, pane: nil) {
            case .failure(let failure): return Self.failure(failure.message)
            case .success(let value): page = value
            }
            let forward: Bool
            switch request {
            case .query(let text): store.setTextSearch(page.id, query: text); return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            case .close:
                store.setTextSearch(page.id, query: "")
                host.textPageHideSearch(id)
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            case .next: forward = true
            case .previous: forward = false
            }
            guard page.textSearch?.query.isEmpty == false else { return Self.failure(TextSearchFailure.noQuery.message) }
            guard let step = await host.textPageStep(id, forward: forward, changes: false) else {
                return Self.failure(TextSearchFailure.notLoaded.message)
            }
            return answer("\(step.current) of \(step.count)")
        case .changes(let forward):
            if case .failure(let failure) = store.textChangesPage(id, pane: nil) { return Self.failure(failure.message) }
            guard let step = await host.textPageStep(id, forward: forward, changes: true) else {
                return Self.failure(TextChangesFailure.notLoaded.message)
            }
            guard step.count > 0 else { return Self.failure(TextChangesFailure.noChanges.message) }
            return answer("\(step.current) of \(step.count)")
        case .files(let file):
            if case .failure(let failure) = store.textFilesPage(id, pane: nil) { return Self.failure(failure.message) }
            guard let step = await host.textPageGo(id, file: file), let path = step.path else {
                return Self.failure(TextChangesFailure.noFile(file).message)
            }
            return answer("\(step.current) of \(step.count): \(path)")
        case .openFile: return Self.failure(ControlActionsUnsupported.message("session.overlay.open.file"))
        case .diff: return Self.failure(ControlActionsUnsupported.message("session.overlay.diff"))
        }
    }

    /// textLog is the log request an open carries, as the Mac's dispatcher reads it.
    static func textLog(_ args: ControlArgs?) -> TextLog? {
        let follow = args?.followFile == true
        guard args?.tail != nil || follow else { return nil }
        return TextLog(tail: args?.tail ?? TextPage.defaultTail, follow: follow)
    }
}
