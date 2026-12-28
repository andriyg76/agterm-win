@testable import AgtermWinKit
import Testing

struct ReviewStripLayoutTests {
    @Test func aNarrowingStripKeepsTheButtonsThatEndAReview() {
        let all: [ReviewStripLayout.Item] = [.init(.parts, width: 90), .init(.inbox, width: 70), .init(.notes, width: 70), .init(.hide, width: 90),
                                              .init(.fileNote, width: 80), .init(.changes, width: 80), .init(.later, width: 60),
                                              .init(.cancel, width: 70), .init(.submit, width: 80)]
        let fit = { (width: Double) in ReviewStripLayout.layout(all, width: width, titleMin: 60, more: 30) }
        let optional: [ReviewStripLayout.Button] = [.parts, .inbox, .notes, .hide, .fileNote, .changes]

        #expect(fit(1000) == .init(shown: all.map(\.button), overflow: [], titleWidth: 310))
        #expect(fit(760) == .init(shown: all.map(\.button), overflow: [], titleWidth: 70))
        #expect(fit(700) == .init(shown: [.parts, .inbox, .notes, .hide, .fileNote, .later, .cancel, .submit], overflow: [.changes],
                                  titleWidth: 60))
        #expect(fit(300) == .init(shown: [.later, .cancel, .submit], overflow: optional, titleWidth: 60))
        #expect(fit(150) == .init(shown: [.later, .cancel, .submit], overflow: optional, titleWidth: 0))
    }
}
