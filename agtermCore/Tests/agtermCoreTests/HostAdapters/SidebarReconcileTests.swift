import Foundation
import Testing
@testable import agtermCore

@Suite struct SidebarReconcileTests {
    typealias Row = SidebarReconcile.Row<String, String>

    private func rows(_ pairs: [(String, String)]) -> [Row] { pairs.map { Row(shape: $0.0, content: $0.1) } }

    @Test func theFirstBuildRebuilds() {
        #expect(SidebarReconcile.plan(from: nil, to: rows([("a", "1")])) == .rebuild)
    }

    @Test func aContentChangeRedrawsOnlyItsRows() {
        let before = rows([("a", "1"), ("b", "2"), ("c", "3")])
        let after = rows([("a", "1"), ("b", "busy"), ("c", "done")])
        #expect(SidebarReconcile.plan(from: before, to: after) == .update([1, 2]))
    }

    @Test func nothingChangedRedrawsNothing() {
        let same = rows([("a", "1"), ("b", "2")])
        #expect(SidebarReconcile.plan(from: same, to: same) == .update([]))
    }

    @Test func anAddedRemovedOrMovedRowRebuilds() {
        let before = rows([("a", "1"), ("b", "2")])
        #expect(SidebarReconcile.plan(from: before, to: rows([("a", "1"), ("b", "2"), ("c", "3")])) == .rebuild)
        #expect(SidebarReconcile.plan(from: before, to: rows([("a", "1")])) == .rebuild)
        #expect(SidebarReconcile.plan(from: before, to: rows([("b", "2"), ("a", "1")])) == .rebuild)
    }
}
