import agtermCore

/// WindowsPresentation is what agterm-win's hello lists to an agterm-server: the kinds it handles. The origin refuses
/// or keeps the rest. Every kind core supports is in `handled` or `unhandled`, so a new upstream kind needs a decision.
@MainActor
public enum WindowsPresentation {
    public static let handled: Set<String> = Set(PresentationHub.pageKinds + PresentationHub.pickKinds + [
        "status", "sound", "hud", "notify", "context", "info", "message", "mail",
        PresentationHub.askFormKind, PresentationHub.askOtherKind, PresentationHub.jobTokenKind,
        PresentationHub.statusShapesKind, PresentationHub.statusCheckmarkKind, PresentationHub.statusClearKind,
        PresentationHub.pendingSnapshotKind, PresentationHub.presenterVacantKind, PresentationHub.offerIdentityKind,
        PresentationHub.endedKind, PresentationHub.pageContentKind, PresentationHub.pageDocumentKind, PresentationHub.pageTextKind,
        PresentationHub.pageFilesKind, PresentationHub.pageExpandKind, PresentationHub.pagePdfKind,
        PresentationHub.progressKind, PresentationHub.jobProgressKind,
    ])

    /// unhandled lists what an agterm-win viewer cannot show yet: companion following,
    /// a server window's pane layout (an attached row takes it), respawns and leads, link clicks and snapshots, point-sized overlays, a markdown page's links,
    /// a page on the origin's own loopback and pages taking dropped files (ports in #398), and the phone's
    /// lead devices, view reports and held questions (#489).
    public static let unhandled: Set<String> = [
        "layout",
        PresentationHub.companionsKind, PresentationHub.restartRespawnKind, PresentationHub.leadReportKind,
        PresentationHub.linkClickKind, PresentationHub.linkSnapshotKind, PresentationHub.overlayPointsKind,
        PresentationHub.pageLinksKind, PresentationHub.pageForwardKind,
        PresentationHub.pageAcceptKind,
        PresentationHub.leadDeviceKind, PresentationHub.viewReportKind, PresentationHub.heldQuestionKind,
    ]

    /// kinds is the hello's list, in core's order.
    public static let kinds = PresentationHub.supportedKinds.filter(handled.contains)

    /// attachedKinds is an attached row's hello: no page or program overlay comes to one yet, so the origin keeps them,
    /// and with them a `session.progress` write to an overlay job;
    /// the origin's pane layout comes, so a split made there shows on the row (#380).
    public static let attachedKinds = PresentationHub.supportedKinds.filter {
        (handled.contains($0) || $0 == "layout")
            && !PresentationHub.pageKinds.contains($0) && !$0.hasPrefix("page.") && $0 != PresentationHub.jobTokenKind
            && $0 != PresentationHub.jobProgressKind
    }
}
