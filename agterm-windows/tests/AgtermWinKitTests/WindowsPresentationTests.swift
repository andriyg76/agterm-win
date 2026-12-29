import AgtermWinKit
import Testing
import agtermCore

@MainActor
struct WindowsPresentationTests {
    @Test func everyCoreKindIsDecidedOnce() {
        #expect(WindowsPresentation.handled.union(WindowsPresentation.unhandled) == Set(PresentationHub.supportedKinds))
        #expect(WindowsPresentation.handled.isDisjoint(with: WindowsPresentation.unhandled))
    }

    @Test func theHelloListsTheHandledKindsAndKeepsFormsAndPages() {
        let kinds = Set(WindowsPresentation.kinds)
        #expect(kinds == WindowsPresentation.handled)
        #expect(kinds.isSuperset(of: [PresentationHub.askFormKind, PresentationHub.askOtherKind] + PresentationHub.pageKinds + PresentationHub.pickKinds))
        #expect(kinds.isSuperset(of: [PresentationHub.pageContentKind, PresentationHub.pageDocumentKind, PresentationHub.pageTextKind,
                                      PresentationHub.pageFilesKind, PresentationHub.pageExpandKind, PresentationHub.pageAcceptKind]))
        #expect(!kinds.contains(PresentationHub.pageLinksKind) && !kinds.contains(PresentationHub.overlayPointsKind))
        // #402: a server's `session.progress` writes reach a server row's panes and the overlay jobs this window shows
        #expect(kinds.isSuperset(of: [PresentationHub.progressKind, PresentationHub.jobProgressKind]))
        // a server's files reach an `open` rule or a save here as copies, and its reviews show in this window
        #expect(kinds.isSuperset(of: [PresentationHub.linkClickKind, PresentationHub.linkSnapshotKind, PresentationHub.linkSaveKind]))
        #expect(kinds.contains(PresentationHub.pageReviewKind))
    }

    @Test func anAttachedRowsHelloLeavesPagesAndProgramOverlaysToTheOrigin() {
        let kinds = Set(WindowsPresentation.attachedKinds)
        let attachedOnly = ["layout", PresentationHub.companionsKind, PresentationHub.restartRespawnKind, PresentationHub.nameKind]
        #expect(kinds.isSubset(of: WindowsPresentation.handled.union(attachedOnly)))
        #expect(kinds.isSuperset(of: ["status", "hud", "notify", "sound", "mail", PresentationHub.askFormKind, PresentationHub.endedKind]
            + attachedOnly
            + PresentationHub.pickKinds))
        #expect(kinds.isDisjoint(with: PresentationHub.pageKinds + [PresentationHub.pageContentKind, PresentationHub.pageTextKind,
                                                                   PresentationHub.jobTokenKind, PresentationHub.jobProgressKind,
                                                                   PresentationHub.linkClickKind, PresentationHub.linkSnapshotKind,
                                                                   PresentationHub.linkSaveKind, PresentationHub.pageReviewKind]))
        #expect(kinds.contains(PresentationHub.progressKind))
    }

    @Test func bothHellosTakeThePhonesViewReportsHeldQuestionsLeadDevicesAndLeadReports() {
        let phone: Set<String> = [PresentationHub.viewReportKind, PresentationHub.heldQuestionKind, PresentationHub.leadDeviceKind,
                                  PresentationHub.leadReportKind]
        #expect(Set(WindowsPresentation.kinds).isSuperset(of: phone))
        #expect(Set(WindowsPresentation.attachedKinds).isSuperset(of: phone))
    }

    // upstream #1196 (#623): an attached row takes the origin's manual name and sends renames back; a server window's
    // rows rename through the server, so its hello leaves the kind out
    @Test func onlyAnAttachedRowTakesTheOriginsName() {
        #expect(WindowsPresentation.attachedKinds.contains(PresentationHub.nameKind))
        #expect(!WindowsPresentation.kinds.contains(PresentationHub.nameKind))
        #expect(WindowsPresentation.unhandled.contains(PresentationHub.nameKind))
    }
}
