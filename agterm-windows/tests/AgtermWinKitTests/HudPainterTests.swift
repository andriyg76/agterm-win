import AgtermWinKit
import agtermCore
import Testing

struct HudPainterTests {
    private let reset = "\u{1b}[0m\u{1b}[H\u{1b}[J"
    private let down = "\u{1b}[E"

    @Test func aPlainMessageCentersInTheGridAndItsDetailIsDimmed() {
        let body = HudLayout.renderedBody(for: HudSpec(message: "done", detail: "ok"), grid: (columns: 20, rows: 7), ownerPid: 1)
        let frame = HudPainter.frame(body, tick: 0)
        // three rows (message, separator, detail) in seven leave two above
        #expect(frame.output == reset + down + down + "\u{1b}[8Cdone" + down + down + "\u{1b}[9C\u{1b}[2mok" + "\u{1b}[0m")
        #expect(!frame.spins && frame.interval == 0.5)
    }

    @Test func theSpinnerTakesTheFirstRowAndAdvancesWithTheTick() {
        let spec = HudSpec(message: "build", spinner: .bar)
        let body = HudLayout.renderedBody(for: spec, grid: (columns: 12, rows: 1), ownerPid: 1)
        let first = HudPainter.frame(body, tick: 0), second = HudPainter.frame(body, tick: 1), wrapped = HudPainter.frame(body, tick: 4)
        #expect(first.spins && first.interval == 0.1)
        #expect(first.output == reset + "\u{1b}[2C| build\u{1b}[0m")
        #expect(second.output.contains("/ build") && wrapped.output == first.output)
    }

    @Test func theTextColorWrapsTheWholeFrame() {
        let body = HudLayout.renderedBody(for: HudSpec(message: "hi", textColor: "#ff8000"), grid: (columns: 2, rows: 1), ownerPid: 1)
        #expect(HudPainter.frame(body, tick: 0).output == reset + "\u{1b}[38;2;255;128;0mhi\u{1b}[0m")
    }

    @Test func markdownRowsKeepTheirStylingAndShareOneOffset() {
        let spec = HudSpec(message: "## Result\n- **tests:** 412 passed", markdown: true)
        let grid = (columns: 40, rows: 6)
        let body = HudLayout.renderedBody(for: spec, grid: grid, ownerPid: 1)
        let output = HudPainter.frame(body, tick: 0).output
        #expect(!output.contains("**") && !output.contains("## "))
        #expect(output.contains("Result") && output.contains("412 passed") && output.contains("\u{1b}[1"))
        let rows = output.components(separatedBy: down).filter { $0.contains("Result") || $0.contains("412") }
        #expect(rows.count == 2 && Set(rows.map { row in row.prefix { $0 != "C" } }).count == 1)
    }

    @Test func aMissingOrBrokenHeaderFallsBackToTheScriptsBox() {
        let frame = HudPainter.frame("x y z\nhello\n", tick: 3)
        // the script's built-in box is 40 columns by 5 rows
        #expect(frame.output == reset + down + down + "\u{1b}[17Chello\u{1b}[0m")
        #expect(!frame.spins)
    }
}

struct HudPlacementTests {
    private let area = NativeOverlay.Rect(x: 100, y: 50, width: 1000, height: 600)
    private let size = HudPanelSize(widthPercent: 40, heightPercent: 10, heightPoints: 100)

    @Test(arguments: [
        (HudPosition.center, Int32(400), Int32(300)),
        (.topLeft, 200, 110), (.topRight, 600, 110),
        (.bottomLeft, 200, 490), (.bottomCenter, 400, 490), (.centerRight, 600, 300),
    ])
    func eachAnchorKeepsTheEdgeMargin(position: HudPosition, x: Int32, y: Int32) {
        let rect = HudPlacement.rect(for: HudSpec(message: "m", position: position), size: size, in: area)
        #expect(rect == NativeOverlay.Rect(x: x, y: y, width: 400, height: 100))
    }

    @Test func aStickyPanelReachesTheEdge() {
        let rect = HudPlacement.rect(for: HudSpec(message: "m", position: .bottomRight, sticky: true), size: size, in: area)
        #expect(rect == NativeOverlay.Rect(x: 700, y: 550, width: 400, height: 100))
    }

    @Test func anUnmeasuredHeightTakesItsPercentOfTheArea() {
        let rect = HudPlacement.rect(for: HudSpec(message: "m"), size: HudPanelSize(widthPercent: 50, heightPercent: 20), in: area)
        #expect(rect == NativeOverlay.Rect(x: 350, y: 290, width: 500, height: 120))
    }

    @Test func theFontSizeScalesTheCells() {
        let metrics = HudPlacement.metrics(cellWidth: 8, cellHeight: 16, padding: 4, area: area, terminalPoints: 10,
                                           spec: HudSpec(message: "m", fontSize: 20))
        #expect(metrics == PaneMetrics(cellWidth: 16, cellHeight: 32, paneWidth: 1000, paneHeight: 600, paddingWidth: 4, paddingHeight: 4))
    }
}
