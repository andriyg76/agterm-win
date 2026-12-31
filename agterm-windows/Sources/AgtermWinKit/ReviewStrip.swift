import agtermCore

/// ReviewStrip is what a review's native strip offers for its status, as a Mac's NativeReviewActions draws it: the lists,
/// the notes, the note on the whole file, Later while the review is away from its session, Cancel and Submit. While
/// Cancel or Submit asks for a second press only those two are shown, so the second press cannot land on another button.
public enum ReviewStrip {
    public enum Style: Equatable, Sendable {
        case plain
        /// main is Submit in the theme's accent; held is Submit while questions are still open, muted; on is a toggle that is on.
        case main, held, on
    }

    public struct Item: Equatable, Sendable {
        public let button: ReviewStripLayout.Button
        public let title: String
        public let count: Int?
        public let enabled: Bool
        public let style: Style
        public let tip: String

        /// label is the button's text, its count after it.
        public var label: String { count.map { "\(title) \($0)" } ?? title }
    }

    /// Diff is a diff review's layout: whether it shows whole files, and whether they fit.
    public struct Diff: Equatable, Sendable {
        public let whole: Bool
        public let fits: Bool
        public init(whole: Bool, fits: Bool) {
            self.whole = whole
            self.fits = fits
        }
    }

    public static func items(_ status: ReviewStatus, diff: Diff? = nil) -> [Item] {
        var items: [Item] = []
        func add(_ button: ReviewStripLayout.Button, _ title: String, count: Int? = nil, enabled: Bool = true, style: Style = .plain,
                 tip: String) {
            items.append(Item(button: button, title: title, count: count, enabled: enabled, style: style, tip: tip))
        }
        if status.alert == nil {
            if let diff {
                add(.changes, L10n.t("review.changes"), enabled: diff.fits, style: diff.whole ? .plain : .on,
                    tip: !diff.fits ? L10n.t("review.tip.tooLarge") : diff.whole ? L10n.t("review.tip.changedParts") : L10n.t("review.tip.wholeFiles"))
            }
            if status.hasParts { add(.parts, L10n.t("review.parts"), tip: L10n.t("review.tip.parts")) }
            if status.cards > 0 { add(.inbox, L10n.t("review.inbox"), count: status.unanswered, tip: L10n.t("review.tip.inbox")) }
            add(.notes, L10n.t("review.notes"), count: status.notes, enabled: status.notes > 0, tip: L10n.t("review.tip.notes"))
            add(.hide, status.notesHidden ? L10n.t("review.showNotes") : L10n.t("review.hideNotes"), enabled: status.notes + status.cards > 0,
                tip: status.notesHidden ? L10n.t("review.tip.showNotes") : L10n.t("review.tip.hideNotes"))
            add(.fileNote, L10n.t("review.fileNote"), enabled: status.ready, tip: L10n.t("review.tip.fileNote"))
            if status.away { add(.later, L10n.t("review.later"), tip: L10n.t("review.tip.later")) }
            if status.unsaved { add(.again, L10n.t("review.again"), tip: L10n.t("review.tip.again")) }
        }
        add(.cancel, status.alert?.button == .cancel ? status.cancelLabel : L10n.t("common.cancel"), tip: L10n.t("review.tip.cancel"))
        let held = status.open > 0
        add(.submit, status.alert?.button == .submit ? status.submitLabel : L10n.t("review.submit"), count: held && status.alert?.button != .submit ? status.open : nil, enabled: status.ready,
            style: held ? .held : .main, tip: held ? L10n.t("review.tip.open") : L10n.t("review.tip.submit"))
        return items
    }

    /// content is the strip for `status` at `width` pixels and `dpi`, with `measure` giving a label's width in the strip's
    /// font: Close gives way to the review's buttons, a problem takes the title's place, and what has no room goes behind "…".
    public static func content(identity: String, status: ReviewStatus, diff: Diff? = nil, width: Int32, dpi: UInt32,
                               measure: (String) -> Int32) -> PageStrip.Content {
        func s(_ value: Int32) -> Int32 { PageStrip.scaled(value, dpi) }
        let items = items(status, diff: diff)
        var faces: [PageStrip.Button: PageStrip.Face] = [:]
        for item in items {
            faces[.review(item.button)] = PageStrip.Face(label: item.label, tip: item.tip, style: item.style, width: measure(item.label))
        }
        let measured = items.map { ReviewStripLayout.Item($0.button, width: Double((faces[.review($0.button)]?.width ?? 0) + 2 * s(9) + s(6))) }
        let fit = ReviewStripLayout.layout(measured, width: Double(width - 2 * s(10)), titleMin: Double(s(80)), more: Double(s(22) + s(10)))
        var trailing = fit.shown.map { PageStrip.Button.review($0) }
        if !fit.overflow.isEmpty {
            let first = trailing.firstIndex { if case .review(let button) = $0 { button.pinned } else { false } } ?? trailing.endIndex
            trailing.insert(.more, at: first)
        }
        let disabled = Set(items.filter { !$0.enabled }.map { PageStrip.Button.review($0.button) })
        return PageStrip.Content(identity: identity, title: status.problem, trailing: trailing, disabled: disabled, faces: faces,
                                 alarm: status.problem != nil)
    }

    /// overflow are the items a narrow strip leaves behind "…", for its menu.
    public static func overflow(_ content: PageStrip.Content, status: ReviewStatus, diff: Diff? = nil) -> [Item] {
        items(status, diff: diff).filter { !content.trailing.contains(.review($0.button)) }
    }
}
