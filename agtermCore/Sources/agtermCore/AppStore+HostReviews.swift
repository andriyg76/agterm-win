import Foundation

extension AppStore {
    /// takeReviews names this store's window `id` and puts back the open reviews of its sessions, as the library does for a
    /// window it loads; call it once the window's sessions are loaded.
    public func takeReviews(window id: UUID) {
        windowID = id
        workspaces.flatMap(\.sessions).forEach(restoreReviews)
    }
}

/// HostReviews routes reviews for a host that keeps its windows itself rather than in a `WindowLibrary` (agterm-win), as
/// `WindowLibrary+Review` does: `stores` are the open local windows' stores by window id, and a review whose window is
/// closed lives on in the registry alone until the window opens again.
@MainActor
public final class HostReviews {
    private let stores: @MainActor () -> [UUID: AppStore]
    private let registry: ReviewRegistry

    public init(registry: ReviewRegistry = .shared, stores: @escaping @MainActor () -> [UUID: AppStore]) {
        self.registry = registry
        self.stores = stores
    }

    /// adopt takes over the reviews an earlier run left open: events and readiness go to the open store of the review's
    /// window, and a review whose window `held` does not list, or no longer holds its session, is cancelled. `held` lists
    /// every local window, open or closed, with its sessions, nil for one whose saved tree cannot be read.
    public func adopt(held: [UUID: Set<UUID>?]) {
        registry.onEvent = { [weak self] event in self?.store(of: event.place)?.emitReview(event) }
        registry.onReady = { [weak self] place in self?.store(of: place)?.reviewReady(inSession: place.session) }
        let lost = registry.reviews { place in
            guard let window = place.window, let sessions = held[window] else { return true }
            return sessions.map { !$0.contains(place.session) } ?? false
        }
        for entry in lost { _ = endReview(entry.review.id, .cancelled, by: .control) }
    }

    /// store is the open store of review `id`'s window.
    public func store(ofReview id: UUID) -> AppStore? { registry.entry(id).flatMap { store(of: $0.place) } }

    private func store(of place: ReviewPlace) -> AppStore? { place.window.flatMap { stores()[$0] } }

    /// endReview ends review `id` whether its window is open or closed.
    public func endReview(_ id: UUID, _ outcome: ReviewOutcome, by route: ReviewRoute, with answers: ReviewAnswers? = nil) -> ReviewFailure? {
        guard let store = store(ofReview: id) else { return registry.end(id, outcome, by: route, with: answers) }
        return store.endReview(id, outcome, by: route, with: answers)
    }

    /// closeReview does what the screen that shows review `id` asked.
    public func closeReview(_ id: UUID, _ exit: ReviewExit) -> ReviewFailure? {
        guard let store = store(ofReview: id) else { return .refused("the window of the review is closed") }
        return store.closeReview(id, exit)
    }

    /// moveReview shows review `id` over session `target` of the window that holds it.
    public func moveReview(_ id: UUID, to target: UUID) async -> ReviewFailure? {
        guard let store = store(ofReview: id) else {
            return registry.entry(id) == nil ? registry.missing(id) : .refused("the window of the review is closed")
        }
        return await store.moveReview(id, to: target)
    }

    /// putReviewAside marks review `id` as one for later whether its window is open or closed.
    public func putReviewAside(_ id: UUID) async -> ReviewFailure? {
        guard let store = store(ofReview: id) else { return registry.setLater(of: id, Date()) }
        return await store.putReviewAside(id)
    }

    /// cancelReviews ends every open review of window `id`, which is deleted.
    public func cancelReviews(ofWindow id: UUID) {
        for entry in registry.reviews(where: { $0.window == id }) { _ = endReview(entry.review.id, .cancelled, by: .control) }
    }
}
