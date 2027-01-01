import Foundation
import agtermCore

/// PageCalls is what a local `--js` file page's current document offers through `agterm.expose`, the calls waiting on
/// it, and the events it sends through `agterm.emit` (upstream #1483, #1493): the Mac's `HtmlPageCalls` over WebView2's
/// messages (`PageCallScripts`). The page's scripts run through `run`; `shown` is its load state while it is on a
/// session, nil once it closed; `emit` records an event, false when the page no longer sits anywhere.
@MainActor
public final class PageCalls {
    public typealias Shown = (state: HtmlLoadState, error: String?)

    private let run: @MainActor (String) -> Void
    private let shown: @MainActor () -> Shown?
    private let emit: @MainActor (PageEvent) -> Bool
    // the document that spoke last at its start; what it registered, by method, to the token of its registration
    private var document: String?
    private var methods: [String: String] = [:]
    private var waiting: [Int: Waiter] = [:]
    private var nextCall = 0

    public init(run: @escaping @MainActor (String) -> Void, shown: @escaping @MainActor () -> Shown?,
                emit: @escaping @MainActor (PageEvent) -> Bool) {
        self.run = run
        self.shown = shown
        self.emit = emit
    }

    /// offered lists the current document's registered names in sorted order, nil for none.
    public var offered: [String]? {
        methods.isEmpty ? nil : methods.keys.sorted()
    }

    /// call runs `call.method` in the page's current document and waits for its answer. Giving up at `deadline` does not
    /// stop the handler.
    public func call(_ call: PageCall, deadline: Duration = .seconds(30)) async -> PageCallOutcome {
        guard let page = shown() else { return .failure(.noService, OverlayCallError.noService) }
        switch page.state {
        case .loading: return .failure(.notReady, OverlayCallError.loading)
        case .failed: return .failure(.failed, page.error ?? OverlayCallError.loadFailed)
        case .loaded: break
        }
        guard let token = methods[call.method] else { return .failure(.noMethod, OverlayCallError.noMethod(call.method)) }
        guard waiting.count < PageCallScripts.maxCalls else {
            return .failure(.busy, OverlayCallError.pageBusy(PageCallScripts.maxCalls))
        }
        guard let params = try? JSONEncoder().encode(call.params) else { return .failure(.invalidArgs, OverlayCallError.encodeParams) }
        nextCall += 1
        let id = nextCall
        let script = PageCallScripts.invokeScript(id: id, token: token, method: call.method, params: String(decoding: params, as: UTF8.self),
                                                  wait: Int(deadline / .milliseconds(1)))
        let answer = await withCheckedContinuation { (continuation: CheckedContinuation<Answer, Never>) in
            let waiter = Waiter(continuation)
            waiting[id] = waiter
            waiter.timer = Task { [weak self] in
                guard (try? await Task.sleep(for: deadline)) != nil else { return }
                self?.settle(id, .failure(.timeout, OverlayCallError.timeout))
            }
            run(script)
        }
        switch answer {
        case .failure(let code, let message): return .failure(code, message)
        case .json(let text):
            // off the main actor: an answer near the limit takes long enough to decode to stall the window
            let value = await Task.detached { try? JSONDecoder().decode(ControlJSON.self, from: Data(text.utf8)) }.value
            return value.map(PageCallOutcome.value) ?? .failure(.failed, OverlayCallError.invalidAnswer(call.method))
        }
    }

    /// receive handles a calls message from the page and returns the script that settles the page's promise, if any.
    public func receive(_ message: PageCallScripts.Message) -> String? {
        if case .hello(let document) = message {
            if document != self.document { adopt(document) }
            return nil
        }
        // a page that spoke before its start reached the host is adopted; a replaced document has no more say
        if self.document == nil { adopt(message.document) }
        let current = message.document == self.document
        switch message {
        case .hello:
            return nil
        case .answer(let call, _, let json, let code, let error):
            guard current else { return nil }
            if let json {
                settle(call, .json(json))
            } else {
                settle(call, .failure(code.map(ControlErrorCode.init(rawValue:)) ?? .failed, error ?? OverlayCallError.failed))
            }
            return nil
        case .register(let id, _, let token, let names):
            guard current else { return PageCallScripts.settleScript(id: id, refusal: OverlayCallError.gone) }
            // no names is a removal, which leaves a later registration of the same names alone
            if names.isEmpty {
                methods = methods.filter { $0.value != token }
                return PageCallScripts.settleScript(id: id, refusal: nil)
            }
            // String equality is canonical, so two names JavaScript tells apart can still be one here
            guard Set(names).count == names.count, names.allSatisfy({ methods[$0] == nil || methods[$0] == token }) else {
                return PageCallScripts.settleScript(id: id, refusal: OverlayCallError.duplicateMethod)
            }
            for name in names { methods[name] = token }
            return PageCallScripts.settleScript(id: id, refusal: nil)
        case .event(let id, _, let event):
            // a page may emit while it loads, but a document left by a failed load may not
            guard current, let page = shown(), page.state != .failed else { return PageCallScripts.settleScript(id: id, refusal: OverlayCallError.gone) }
            switch event {
            case .failure(let refusal): return PageCallScripts.settleScript(id: id, refusal: refusal.message)
            case .success(let event): return PageCallScripts.settleScript(id: id, refusal: emit(event) ? nil : OverlayCallError.gone)
            }
        case .invalid(let id, _):
            return PageCallScripts.settleScript(id: id, refusal: OverlayCallError.invalidRegistration)
        }
    }

    /// documentGone forgets the document, which closed or whose process ended, and answers every call waiting on it.
    public func documentGone() {
        document = nil
        forget()
    }

    private func adopt(_ document: String) {
        self.document = document
        forget()
    }

    private func forget() {
        methods.removeAll()
        for id in Array(waiting.keys) { settle(id, .failure(.gone, OverlayCallError.gone)) }
    }

    private func settle(_ id: Int, _ answer: Answer) {
        guard let waiter = waiting.removeValue(forKey: id) else { return }
        waiter.timer?.cancel()
        waiter.continuation.resume(returning: answer)
    }

    private enum Answer {
        case json(String)
        case failure(ControlErrorCode, String)
    }

    private final class Waiter {
        let continuation: CheckedContinuation<Answer, Never>
        var timer: Task<Void, Never>?

        init(_ continuation: CheckedContinuation<Answer, Never>) {
            self.continuation = continuation
        }
    }
}
