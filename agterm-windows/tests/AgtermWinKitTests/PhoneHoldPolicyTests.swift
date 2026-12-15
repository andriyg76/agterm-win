import AgtermWinKit
import Testing

// umputun/agterm#1197 (#624): a question is held for the phone only while nobody is at this PC or an attached one
struct PhoneHoldPolicyTests {
    @Test func awayNeedsThisPCAndEveryAttachedViewerIdle() {
        #expect(PhoneHoldPolicy.away(pcInUse: false, viewerInUse: false))
        #expect(!PhoneHoldPolicy.away(pcInUse: true, viewerInUse: false))
        #expect(!PhoneHoldPolicy.away(pcInUse: false, viewerInUse: true))
    }

    @Test func aPCInUseHoldsNothingWhicheverSessionItShows() {
        // the pane being off screen no longer matters: a PC in use keeps the question in Claude
        #expect(!PhoneHoldPolicy.mayHold(phonePaired: true, away: false, servesWindow: true, viewedByAttached: false))
        #expect(PhoneHoldPolicy.mayHold(phonePaired: true, away: true, servesWindow: true, viewedByAttached: false))
    }

    @Test func eachOtherConditionStillRefusesAHold() {
        #expect(!PhoneHoldPolicy.mayHold(phonePaired: false, away: true, servesWindow: true, viewedByAttached: false))
        #expect(!PhoneHoldPolicy.mayHold(phonePaired: true, away: true, servesWindow: false, viewedByAttached: false))
        #expect(!PhoneHoldPolicy.mayHold(phonePaired: true, away: true, servesWindow: true, viewedByAttached: true))
    }
}
