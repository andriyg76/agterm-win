import Foundation
import Testing
@testable import agtermCore

@MainActor
struct BadgeResetTests {
    @Test func eachModeClearsOnItsOwnKeystrokes() {
        #expect(BadgeReset.clears(unseen: 1, keystroke: .other, reset: .firstKey))
        #expect(BadgeReset.clears(unseen: 1, keystroke: .interrupt, reset: .firstKey))
        #expect(!BadgeReset.clears(unseen: 1, keystroke: .other, reset: .enter))
        #expect(BadgeReset.clears(unseen: 1, keystroke: .submit, reset: .enter))
        #expect(!BadgeReset.clears(unseen: 1, keystroke: .submit, reset: .never))
    }

    @Test func aSessionWithNoBadgeHasNothingToClear() {
        #expect(!BadgeReset.clears(unseen: 0, keystroke: .submit, reset: .firstKey))
    }

    @Test func typingLowersTheStoreSessionsBadgeAsTheSettingSays() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        session.unseenCount = 3
        #expect(!store.clearUnseen(by: .other, reset: .enter, forSession: session.id))
        #expect(session.unseenCount == 3)
        #expect(store.clearUnseen(by: .submit, reset: .enter, forSession: session.id))
        #expect(session.unseenCount == 0)
        #expect(!store.clearUnseen(by: .submit, reset: .enter, forSession: session.id))
    }

    @Test func badgeResetDefaultsToTheFirstKey() {
        #expect(AppSettings().effectiveBadgeReset == .firstKey)
        #expect(AppSettings(badgeReset: "enter").effectiveBadgeReset == .enter)
        #expect(AppSettings(badgeReset: "bogus").effectiveBadgeReset == .firstKey)
    }
}
