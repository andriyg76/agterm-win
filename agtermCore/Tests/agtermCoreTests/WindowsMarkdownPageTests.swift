#if os(Windows)
import Foundation
import Testing
@testable import agtermCore

// agterm-server on Windows serves a markdown page with links from a drive path (#470)
struct WindowsMarkdownPageTests {
    @Test func aDrivePagesLinkGrantServesThePageItsPictureAndItsLinks() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-md-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        for file in ["page.md", "second.md", "dot.png"] { try Data("x".utf8).write(to: base.appendingPathComponent(file)) }
        let folder = base.path.hasPrefix("/") ? String(base.path.dropFirst()) : base.path
        #expect(MarkdownPage.linkGrant(for: folder.uppercased() + "/page.md", home: folder.lowercased()) == nil)
        for spelling in [folder, folder.replacingOccurrences(of: "/", with: "\\"), "/" + folder, folder.uppercased()] {
            let page = spelling + (spelling.contains("\\") ? "\\" : "/") + "page.md"
            let grant = MarkdownPage.linkGrant(for: page)
            #expect(grant != nil, "no grant for \(page)")
            guard let grant else { continue }
            let source = HtmlSource.markdown(path: page)
            for name in ["page.md", "second.md", "dot.png"] {
                for requested in [folder + "/" + name, "/" + folder + "/" + name, grant.root + "/" + name] {
                    #expect(RemotePageResources.content(requested, source: source, links: grant) != nil,
                            "\(requested) refused under \(grant.root) for \(page)")
                }
            }
        }
    }
}
#endif
