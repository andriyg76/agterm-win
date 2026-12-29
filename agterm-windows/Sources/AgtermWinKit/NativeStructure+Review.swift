import Foundation
import agtermCore

/// The `review.*` requirements for the local windows, as the Mac's ControlServer answers them. A server window's
/// reviews are its server's: it keeps them, and this window shows the page the server presents.
extension NativeStructure {
    static let reviewCommands: Set<Command> = [
        .reviewOpen, .reviewShow, .reviewNote, .reviewAnswer, .reviewSubmit, .reviewCancel, .reviewResult, .reviewMove, .reviewLater,
    ]

    public func openReview(_ target: String?, window: String?, options: ControlReviewOpenOptions) async -> ControlResponse {
        guard let host = reviewHost else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("review.open")) }
        // `active` names the session selected when the command arrived, not after its files are read
        let id: UUID
        switch localSession(target, window: window, host: host) {
        case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
        case .success(let resolved): id = resolved
        }
        let request = options.request
        let source: ReviewSource
        switch await Task.detached(priority: .userInitiated, operation: { Result { try ReviewSource.read(request) } }).value {
        case .success(let read): source = read
        case .failure(let error):
            return ControlResponse(ok: false, error: "review.open: \((error as? ReviewOpenError)?.message ?? error.localizedDescription)")
        }
        guard let session = host.localStore.session(withID: id) else { return ControlResponse(ok: false, error: "no such session: \(target ?? "active")") }
        let wasBlocked = session.agentIndicator.status == .blocked
        switch host.localStore.openReview(source, in: id, pane: options.pane, sizePercent: options.sizePercent) {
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
        switch localSession(target, window: nil, host: host) {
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

    /// localSession resolves `target` to a session of this local window; a server window's is refused, since its server
    /// keeps the reviews of its files.
    private func localSession(_ target: String?, window: String?, host: NativeControlHost) -> Result<UUID, NativeControl.Refusal> {
        switch NativeControl.window(window, host: host) {
        case .failure(let refusal): return .failure(refusal)
        case .success(.some): return .failure(NativeControl.Refusal(message: Self.serverReviewRefusal))
        case .success(nil): break
        }
        switch NativeControl.resolve(target, host: host) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let id):
            guard !host.isServerSession(id) else { return .failure(NativeControl.Refusal(message: Self.serverReviewRefusal)) }
            return .success(id)
        }
    }

    static let serverReviewRefusal = "a server session's reviews are its server's: run agtermctl review there"
}
