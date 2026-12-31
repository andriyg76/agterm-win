import AgtermWinKit
import Foundation
import agtermCore

/// ReviewClosing is a Mac's: it saves what is still typed in the reviews a closing window or a quit puts away, giving
/// each screen three seconds, and asks before going on without what could not be saved.
@MainActor
struct ReviewClosing {
    private struct Item {
        let title: String
        let screen: (any ReviewScreen)?
        let id: UUID
    }

    private let reviews: [Item]

    init(windows: [Foundation.UUID]) {
        let registry = ReviewRegistry.shared, windows = Set(windows)
        reviews = registry.reviews(where: { $0.window.map(windows.contains) == true })
            .map { Item(title: $0.review.title, screen: registry.screen(of: $0.review.id), id: $0.review.id) }
    }

    /// isNeeded is false when no review has a screen or an unsaved change.
    var isNeeded: Bool { reviews.contains { $0.screen != nil || ReviewRegistry.shared.entry($0.id)?.unsaved == true } }

    /// save has every screen save what was typed there and says which reviews could not, nil when all is saved.
    func save() async -> String? {
        let answers = reviews.map { review in
            Task {
                let answer = await review.screen?.answer(within: .seconds(3)) ?? .saved
                guard answer == .saved || answer == .unsaved else { return answer }
                return ReviewRegistry.shared.saveAgain(review.id) ? .saved : .unsaved
            }
        }
        var problems: [String] = []
        for (review, answer) in zip(reviews, answers) {
            if let problem = await answer.value.problem { problems.append("The last change of the review “\(review.title)” is not saved: \(problem).") }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    func keepOpen() {
        for review in reviews { review.screen?.resume() }
    }

    /// saveNow asks every screen to save and waits for none, for a Windows shutdown, which waits for no one.
    func saveNow() {
        for review in reviews { review.screen?.flush { _ in } }
    }

    /// save saves as above and, when a review could not be saved, asks whether to go on without that text with `title`
    /// (Close Anyway, Quit Anyway): true when all is saved, false when the user goes on without it, nil when the user keeps
    /// it open, with the input given back.
    func save(orAsk title: String, present: (AppDialog, @escaping (AppDialog.Answer) -> Void) -> Void) async -> Bool? {
        guard let problem = await save() else { return true }
        let dialog = AppDialog(title: "A review is not saved", message: problem,
                               buttons: [ControlAskButton(id: "keep", label: L10n.t("review.keepOpen")), ControlAskButton(id: "go", label: title)],
                               defaultID: "keep", cancelID: "keep", destructiveID: "go")
        let going = await withCheckedContinuation { continuation in
            present(dialog) { continuation.resume(returning: $0.buttonID == "go") }
        }
        if !going { keepOpen() }
        return going ? false : nil
    }
}
