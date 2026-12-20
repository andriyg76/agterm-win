import AgtermWinKit
import agtermCore
import Foundation
import Testing

private struct FixedMeasure: SidebarMeasure {
    func lineHeight(size: Double) -> Double { (size * 1.25).rounded(.up) }
    func width(_ text: SidebarLayout.Text, size: Double) -> Double {
        switch text {
        case .name(let name): Double(name.count) * size / 2
        case .info(let info): Double(info.text.count - 1) * size / 2
        case .glyph: size
        }
    }
}

private func info(_ text: String) -> SidebarInfoLine? {
    SidebarInfoLine(try? SessionInfo.make(source: text, markdown: false, hideAfter: 0).get())
}

private func layout(_ roots: [SidebarLayout.Node], width: Double = 220, density: SidebarDensity = .standard) -> SidebarLayout {
    SidebarLayout(roots, metrics: .init(fontSize: 13, density: density, width: width), measure: FixedMeasure())
}

private func session(_ title: String, info line: String? = nil, glyph: String? = nil, children: [SidebarLayout.Node] = [],
                     expanded: Bool = true) -> SidebarLayout.Node {
    SidebarLayout.Node(id: UUID(), title: title, expanded: expanded, info: line.flatMap(info), glyph: glyph, children: children)
}

struct SidebarLayoutTests {
    // #717: the entry's height is whatever the layout says, so an info line set later moves every entry under it
    @Test func anInfoLineGrowsItsEntryAndMovesTheNextOneDown() {
        let a = session("a"), b = session("b")
        let plain = layout([a, b])
        var withInfo = a
        withInfo.info = info("ideas for 0.46")
        let grown = layout([withInfo, b])
        let infoLine = FixedMeasure().lineHeight(size: 11.5)
        #expect(grown.entries[0].frame.height == plain.entries[0].frame.height + infoLine)
        #expect(grown.entries[1].frame.y == plain.entries[1].frame.y + infoLine)
        #expect(grown.contentHeight == plain.contentHeight + infoLine)
        // the info line sits inside its own entry, never over the next
        let line = try! #require(grown.entries[0].info)
        #expect(line.maxY <= grown.entries[1].frame.y)
    }

    @Test func foldedChildrenAreNotLaidOutAndUnfoldedOnesNestUnderTheirParent() {
        let companion = session("companion")
        let folded = layout([session("parent", children: [companion], expanded: false), session("next")])
        #expect(folded.entries.map(\.title) == ["parent", "next"])
        let open = layout([session("parent", children: [companion]), session("next")])
        #expect(open.entries.map(\.title) == ["parent", "companion", "next"])
        #expect(open.entries[1].parent == 0)
        #expect(open.entries[1].name.x > open.entries[0].name.x)
    }

    // #719: a tip only for an entry drawn cut short, its name or its info line
    @Test func onlyAnEntryDrawnCutShortHasATip() {
        let narrow = layout([session("short"), session(String(repeating: "long name ", count: 6)),
                             session("short", info: String(repeating: "a long info line ", count: 6))], width: 200)
        #expect(!narrow.entries[0].tipped)
        #expect(narrow.entries[1].nameClipped && !narrow.entries[1].infoClipped)
        #expect(!narrow.entries[2].nameClipped && narrow.entries[2].infoClipped)
    }

    @Test func theStatusGlyphNarrowsTheNameSoANameThatFitsWithoutItIsCut() {
        let title = String(repeating: "n", count: 25)
        #expect(!layout([session(title)], width: 220).entries[0].nameClipped)
        #expect(layout([session(title, glyph: "●")], width: 220).entries[0].nameClipped)
    }

    // a click lands on the entry drawn under it, including below an entry made taller by its info line
    @Test func hitsFollowEntriesOfDifferentHeights() throws {
        let sidebar = layout([session("a", info: "line"), session("b", children: [session("c")])])
        let b = sidebar.entries[1]
        #expect(sidebar.hit(x: 100, y: b.frame.y + 1)?.index == 1)
        #expect(sidebar.hit(x: 100, y: sidebar.entries[0].frame.maxY - 1)?.index == 0)
        let chevron = try #require(b.chevron)
        #expect(sidebar.hit(x: chevron.x + 1, y: chevron.y + 1) == .init(index: 1, part: .chevron))
        #expect(sidebar.hit(x: 100, y: sidebar.contentHeight + 1) == nil)
        let drop = try #require(sidebar.drop(atY: b.frame.y + b.frame.height / 2))
        #expect(drop.index == 1 && drop.zone == .on)
    }

    // a re-layout from a remote update keeps the entry at the top where the user left it
    @Test func aRelayoutKeepsTheTopEntryInPlace() {
        let nodes = (0..<30).map { session("s\($0)") }
        let before = layout(nodes)
        let offset = before.entries[10].frame.y + 5
        let anchor = before.anchor(at: offset)
        var changed = nodes
        changed[2].info = info("grew")
        changed.insert(session("new"), at: 0)
        let after = layout(changed)
        #expect(after.offset(for: anchor, fallback: offset, viewport: 200) == after.entries[11].frame.y + 5)
    }

    @Test func revealingScrollsOnlyAsFarAsNeeded() {
        let sidebar = layout((0..<30).map { session("s\($0)") })
        let row = sidebar.entries[0].frame.height
        #expect(sidebar.offset(revealing: 2, from: 0, viewport: 10 * row) == 0)
        #expect(sidebar.offset(revealing: 12, from: 0, viewport: 10 * row) == 3 * row)
        #expect(sidebar.offset(revealing: 1, from: 5 * row, viewport: 10 * row) == row)
    }

    @Test func leftAndRightFoldBeforeTheyMove() {
        let sidebar = layout([session("parent", children: [session("child")])])
        #expect(sidebar.move(from: 1, .left, viewport: 100) == .caret(0))
        #expect(sidebar.move(from: 0, .left, viewport: 100) == .fold(0, expanded: false))
        #expect(sidebar.move(from: 0, .right, viewport: 100) == .caret(1))
        let folded = layout([session("parent", children: [session("child")], expanded: false)])
        #expect(folded.move(from: 0, .right, viewport: 100) == .fold(0, expanded: true))
    }

    @Test func typeAheadFindsTheNextMatchAndWraps() {
        let sidebar = layout([session("alpha"), session("Beta"), session("another")])
        #expect(sidebar.match("a", after: 0) == 2)
        #expect(sidebar.match("a", after: 2) == 0)
        #expect(sidebar.match("be", after: nil) == 1)
        #expect(sidebar.match("z", after: 0) == nil)
    }

    @Test func aWorkspaceRowClickFoldsAfterTheDoubleClickTimeOnlyWhileTheSettingIsOn() {
        let click = { (part: SidebarLayout.Part, double: Bool, workspace: Bool, children: Bool, expands: Bool) in
            SidebarLayout.click(part, double: double, isWorkspace: workspace, hasChildren: children, rowClickExpands: expands)
        }
        #expect(click(.name, false, true, true, true) == .foldLater)
        #expect(click(.name, false, true, true, false) == .caret)
        #expect(click(.row, true, true, true, true) == .fold)
        #expect(click(.name, false, true, false, true) == .caret)
    }

    @Test func theChevronAndAWorkspacesIconFoldAtOnce() {
        #expect(SidebarLayout.click(.chevron, double: false, isWorkspace: false, hasChildren: true, rowClickExpands: false) == .fold)
        #expect(SidebarLayout.click(.icon, double: false, isWorkspace: true, hasChildren: true, rowClickExpands: false) == .fold)
        #expect(SidebarLayout.click(.icon, double: false, isWorkspace: false, hasChildren: true, rowClickExpands: true) == .select)
        #expect(SidebarLayout.click(.name, double: true, isWorkspace: false, hasChildren: false, rowClickExpands: true) == .select)
    }
}
