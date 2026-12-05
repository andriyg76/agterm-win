import AgtermWinKit
import Testing
import agtermCore

struct WindowFramesTests {
    private let primary = WindowFrames.Monitor(frame: .init(left: 0, top: 0, right: 1920, bottom: 1080),
                                               work: .init(left: 0, top: 0, right: 1920, bottom: 1040), scale: 1)
    private let scaled = WindowFrames.Monitor(frame: .init(left: 1920, top: -200, right: 4800, bottom: 1720),
                                              work: .init(left: 1920, top: -200, right: 4800, bottom: 1660), scale: 1.5)
    private let minimum = WindowGeometry.Size(width: 400, height: 300)

    @Test func geometryIsInPointsFromTheMonitorTheWindowMostlyCovers() {
        let window = WindowFrames.Rect(left: 2070, top: -50, right: 3270, bottom: 850)
        let display = WindowFrames.display(of: window, among: [primary, scaled])
        #expect(display == 1)
        #expect(WindowFrames.frame(window, display: 1, monitor: scaled) == ControlWindowFrame(x: 100, y: 100, width: 800, height: 600, display: 1))
        #expect(WindowFrames.display(of: .init(left: -900, top: 0, right: -100, bottom: 600), among: [primary, scaled]) == nil)
    }

    @Test func resizeKeepsTheTopLeftAndClampsIntoTheMinimumAndTheWorkArea() {
        let window = WindowFrames.Rect(left: 2070, top: -50, right: 3270, bottom: 850)
        #expect(WindowFrames.resized(window, width: 1000, height: 500, minimum: minimum, monitor: scaled)
            == .init(left: 2070, top: -50, right: 3570, bottom: 700))
        #expect(WindowFrames.resized(window, width: 100, height: 9000, minimum: minimum, monitor: scaled)
            == .init(left: 2070, top: -50, right: 2670, bottom: 1810))
    }

    @Test func moveIsFromTheMonitorsTopLeftAndKeepsAGrabbableStrip() {
        let window = WindowFrames.Rect(left: 100, top: 100, right: 900, bottom: 700)
        #expect(WindowFrames.moved(window, x: 10, y: 20, monitor: scaled) == .init(left: 1935, top: -170, right: 2735, bottom: 430))
        let far = WindowFrames.moved(window, x: 5000, y: -5000, monitor: primary)
        #expect(far == .init(left: 1840, top: -520, right: 2640, bottom: 80))
    }
}
