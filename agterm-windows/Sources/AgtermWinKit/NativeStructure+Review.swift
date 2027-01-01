import Foundation
import agtermCore

/// The `review.*` requirements for the reviews this PC keeps, as the Mac's ControlServer answers them: over a local session,
/// or over a server window's session, where its copy of the server's sessions holds it and the server never sees it.
extension NativeStructure {
    static let reviewCommands: Set<Command> = [
        .reviewOpen, .reviewShow, .reviewNote, .reviewAnswer, .reviewSubmit, .reviewCancel, .reviewResult, .reviewMove, .reviewLater,
    ]

    public func openReview(_ target: String?, window: String?, options: ControlReviewOpenOptions) async -> ControlResponse {
        guard let host = reviewHost else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("review.open")) }
        // a window here draws no page in one pane, so a review placed there would block its session unseen
        if options.pane != nil { return ControlResponse(ok: false, error: "review.open: --pane is not available on Windows: a review covers the whole session") }
        // `active` names the session selected when the command arrived, not after its files are read
        let id: UUID
        switch reviewSession(target, window: window, host: host) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let resolved): id = resolved
        }
        let request = options.request
        // upstream 0.51's folder reviews, until the Files page is drawn here (#992)
        if request.kind == .folder { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("review.open --folder")) }
        let source: ReviewSource
        switch await Task.detached(priority: .userInitiated, operation: { Result { try ReviewSource.read(request) } }).value {
        case .success(let read): source = read
        case .failure(let error):
            return ControlResponse(ok: false, error: "review.open: \((error as? ReviewOpenError)?.message ?? error.localizedDescription)")
        }
        let store = host.reviewStore
        guard let session = store.session(withID: id) else { return ControlResponse(ok: false, error: "no such session: \(target ?? "active")") }
        let wasBlocked = session.agentIndicator.status == .blocked
        switch store.openReview(source, in: id, pane: options.pane, sizePercent: options.sizePercent) {
        case .failure(let error): return ControlResponse(ok: false, error: "review.open: \(error.message)")
        case .success(let review):
            host.reviewChanged(id, opened: !wasBlocked)
            return ControlDispatcher.reviewReply(review)
        }
    }

    public func endReview(_ id: UUID, outcome: ReviewOutcome, with answers: ReviewAnswers?) async -> ReviewFailure? {
        guard let host = reviewHost else { return .refused(ControlActionsUnsupported.message("review.submit")) }
        let session = ReviewRegistry.shared.entry(id)?.shownAt.session
        defer { host.reviewChanged(session, opened: false) }
        guard outcome == .submitted else { return host.reviews.endReview(id, outcome, by: .control) }
        return await ReviewRegistry.shared.submit(id, revision: answers?.revision) {
            host.reviews.endReview(id, outcome, by: .control, with: answers)
        }
    }

    public func moveReview(_ id: UUID, to target: String) async -> ReviewFailure? {
        guard let host = reviewHost else { return .refused(ControlActionsUnsupported.message("review.move")) }
        let from = ReviewRegistry.shared.entry(id)?.shownAt.session
        switch reviewSession(target, window: nil, host: host) {
        case .failure(let refusal): return .refused(refusal.message)
        case .success(let session):
            let failure = await host.reviews.moveReview(id, to: session)
            host.reviewChanged(from, opened: false)
            host.reviewChanged(session, opened: false)
            return failure
        }
    }

    public var remoteReviews: Set<UUID> { reviewHost?.remoteReviews ?? [] }

    public func runRemoteReview(_ request: ControlRequest, id: UUID) async -> ControlResponse {
        guard let host = reviewHost else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message(request.cmd.rawValue)) }
        return await host.runRemoteReview(request, id: id)
    }

    public func putReviewAside(_ id: UUID) async -> ReviewFailure? {
        guard let host = reviewHost else { return .refused(ControlActionsUnsupported.message("review.later")) }
        let session = ReviewRegistry.shared.entry(id)?.shownAt.session
        defer { host.reviewChanged(session, opened: false) }
        return await host.reviews.putReviewAside(id)
    }

    /// reviewSession resolves `target` to a session of this window, local or its server's.
    private func reviewSession(_ target: String?, window: String?, host: NativeControlHost) -> Result<UUID, NativeControl.Refusal> {
        switch NativeControl.window(window, host: host) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let named?) where named != host.windowID:
            return .failure(NativeControl.Refusal(message: "a review opens in the window that shows its session"))
        case .success: break
        }
        return NativeControl.resolve(target, host: host)
    }

}
