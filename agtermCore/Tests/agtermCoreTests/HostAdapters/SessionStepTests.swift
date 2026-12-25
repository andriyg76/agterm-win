import Foundation
import Testing
@testable import agtermCore

struct SessionStepTests {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID()

    @Test func stepsToTheNextAcceptedIdWrappingAndNeverOntoTheCurrentOne() {
        let order = [a, b, c, d]
        #expect(SessionStep.neighbor(of: b, in: order, forward: true) { $0 == d || $0 == a } == d)
        #expect(SessionStep.neighbor(of: d, in: order, forward: true) { $0 == b } == b)
        #expect(SessionStep.neighbor(of: a, in: order, forward: false) { $0 == c } == c)
        #expect(SessionStep.neighbor(of: b, in: order, forward: true) { $0 == b } == nil)
        #expect(SessionStep.neighbor(of: b, in: [], forward: true) { _ in true } == nil)
    }

    @Test func aRejectedCurrentStillStepsFromItsOwnPlace() {
        #expect(SessionStep.neighbor(of: b, in: [a, b, c, d], forward: true) { $0 != b && $0 != c } == d)
        #expect(SessionStep.neighbor(of: c, in: [a, b, c, d], forward: false) { $0 == a || $0 == d } == a)
    }

    @Test func withNoCurrentTheScanStartsAtAnEdgeOrAtTheFirstAccepted() {
        let order = [a, b, c, d]
        #expect(SessionStep.neighbor(of: nil, in: order, forward: true) { $0 != a } == b)
        #expect(SessionStep.neighbor(of: nil, in: order, forward: false) { $0 != d } == c)
        #expect(SessionStep.neighbor(of: UUID(), in: order, forward: false, startAtFirst: true) { $0 != a } == b)
        #expect(SessionStep.neighbor(of: nil, in: order, forward: true, startAtFirst: true) { _ in false } == nil)
    }
}
