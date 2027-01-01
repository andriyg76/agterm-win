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
        PresentationHub.pageFilesKind, PresentationHub.pageExpandKind, PresentationHub.pageTableKind, PresentationHub.pagePdfKind, PresentationHub.pageAcceptKind,
        PresentationHub.progressKind, PresentationHub.jobProgressKind, PresentationHub.linkClickKind,
        PresentationHub.leadDeviceKind, PresentationHub.viewReportKind, PresentationHub.heldQuestionKind, PresentationHub.leadReportKind,
        // a Linux server's zmx holds a restarted pane's command until a viewer attaches, which the respawn tells it to
        PresentationHub.restartRespawnKind,
        // a server file an `open` rule takes, or a Ctrl+Alt+click saves, comes here as a copy (upstream #1465, #1472)
        PresentationHub.linkSnapshotKind, PresentationHub.linkSaveKind,
        // a pick's hidden search text, matched by `Palette.pickRows` (upstream #1287)
        PresentationHub.pickSearchKind,
        // a server session's review, which the server keeps and this window shows over the page's channel
        PresentationHub.pageReviewKind,
    ])

    /// unhandled lists what an agterm-win viewer cannot show yet: a server window's companion following and pane layout
    /// (an attached row takes both), point-sized overlays, a markdown page's links,
    /// and a page on the origin's own loopback (ports in #398). The session's manual name with `rename` back to the
    /// origin (upstream #1196, #623) comes to an attached row only: a server window's rows rename through the server.
    /// A restored completion (upstream 5456282e, #800) arrives as idle, as to an older viewer.
    public static let unhandled: Set<String> = [
        "layout",
        PresentationHub.companionsKind,
        PresentationHub.overlayPointsKind,
        PresentationHub.pageLinksKind, PresentationHub.pageForwardKind, PresentationHub.nameKind,
        PresentationHub.statusRestoredKind,
        // upstream 0.51, until its parts are drawn here (#992): folder pages and reviews, and another session in a panel
        PresentationHub.pageFolderKind, PresentationHub.pageFolderReviewKind, PresentationHub.sessionPanelKind,
    ]

    /// kinds is the hello's list, in core's order.
    public static let kinds = PresentationHub.supportedKinds.filter(handled.contains)

    /// attachedKinds is an attached row's hello: no page or program overlay comes to one yet, so the origin keeps them,
    /// with them a `session.progress` write to an overlay job, and a click there forwards nothing;
    /// the origin's pane layout comes, so a split made there shows on the row (#380), and its companion membership, which
    /// a top-level row follows (#492), its respawns, which a pane whose attach ended attaches again on (#606), and its
    /// manual name, which a rename here sends back to the origin (upstream #1196, #623).
    public static let attachedKinds = PresentationHub.supportedKinds.filter {
        (handled.contains($0) || ["layout", PresentationHub.companionsKind, PresentationHub.nameKind].contains($0))
            && !PresentationHub.pageKinds.contains($0) && !$0.hasPrefix("page.") && $0 != PresentationHub.jobTokenKind
            && $0 != PresentationHub.jobProgressKind && !$0.hasPrefix("link.")
    }
}
