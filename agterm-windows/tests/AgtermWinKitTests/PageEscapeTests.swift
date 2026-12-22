import AgtermWinKit
import Foundation
import Testing
import agtermCore

@MainActor
struct PageEscapeTests {
    private func store() throws -> (AppStore, Session) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-escape-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: directory))
        let workspace = store.addWorkspace(name: "work")
        return (store, try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp")))
    }

    @Test(arguments: [
        (HtmlSource.text(path: "/tmp/app.log", line: nil), true), (.markdown(path: "/tmp/a.md"), true),
        (.image(path: "/tmp/a.png"), true), (.replica(path: "/r/a.log", content: .text(line: nil)), true),
        (.file(path: "/tmp/a.html", grantRoot: nil), false), (.url(URL(string: "http://localhost:5001/")!), false),
        (.document(path: "/tmp/a.html"), false), (.replica(path: "/r/a.html", content: .html), false),
    ])
    func escapeClosesOnlyAViewer(_ source: HtmlSource, _ closes: Bool) throws {
        let (store, session) = try store()
        let page = HtmlOverlay(source: source)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)

        #expect(store.escapeAction(page.id) == (closes ? .close : nil))
        #expect(store.htmlOverlaySlot(page.id) != nil)
    }

    @Test func aPageThatLeftItsSlotDoesNotClose() throws {
        let (store, session) = try store()
        let page = HtmlOverlay(source: .markdown(path: "/tmp/a.md"))
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)
        store.closeHtmlOverlay(page.id)

        #expect(store.escapeAction(page.id) == nil)
    }

    @Test(arguments: [PageEscape.close, .hide])
    func aURLPageTakesItsEscOption(_ esc: PageEscape) throws {
        let (store, session) = try store()
        let page = HtmlOverlay(source: .url(URL(string: "http://localhost:5001/")!), esc: esc)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)

        #expect(store.escapeAction(page.id) == esc)
    }

    @Test func theScriptPostsTheMessageTheFrameReads() {
        #expect(PageEscapeKeys.script.contains("postMessage({agtermPageEscape: true})"))
        #expect(PageEscapeKeys.message == #"{"agtermPageEscape":true}"#)
    }
}
