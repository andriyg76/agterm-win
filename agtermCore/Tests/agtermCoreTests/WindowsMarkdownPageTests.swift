#if os(Windows)
import Foundation
import Testing
import WinSDK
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

    @Test func aShortNameInsideTheRootIsServedAndOneOrAJunctionLeadingOutIsRefused() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("agterm-md-\(UUID().uuidString)")
        let inside = base.appendingPathComponent("inside-long-folder"), outside = base.appendingPathComponent("outside-long-folder")
        for folder in [inside, outside] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: base) }
        for file in ["page.md", "dot.png"] { try Data("x".utf8).write(to: inside.appendingPathComponent(file)) }
        try Data("x".utf8).write(to: outside.appendingPathComponent("secret.md"))
        let mklink = Process()
        mklink.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ComSpec"] ?? #"C:\Windows\System32\cmd.exe"#)
        mklink.arguments = ["/c", "mklink", "/J", native(inside.appendingPathComponent("jump")), native(outside)]
        mklink.standardOutput = FileHandle.nullDevice
        try mklink.run()
        mklink.waitUntilExit()
        #expect(mklink.terminationStatus == 0)
        let page = inside.appendingPathComponent("page.md").path
        let grant = try #require(MarkdownPage.linkGrant(for: page))
        let source = HtmlSource.markdown(path: page)
        let jump = inside.appendingPathComponent("jump").appendingPathComponent("secret.md").path
        #expect(RemotePageResources.content(jump, source: source, links: grant) == nil, "a junction out of the root")
        let shortInside = short(native(inside)), shortOutside = short(native(outside))
        guard shortInside != native(inside) else { return }  // a volume with 8.3 names turned off
        for name in ["page.md", "dot.png"] {
            #expect(RemotePageResources.content(shortInside + #"\"# + name, source: source, links: grant) != nil, "\(shortInside) \(name)")
        }
        for requested in [shortOutside + #"\secret.md"#, shortInside + #"\..\"# + URL(fileURLWithPath: shortOutside).lastPathComponent + #"\secret.md"#] {
            #expect(RemotePageResources.content(requested, source: source, links: grant) == nil, "\(requested)")
        }
    }

    private func native(_ url: URL) -> String { url.withUnsafeFileSystemRepresentation { String(cString: $0!) } }

    private func short(_ path: String) -> String {
        let long = Array(path.utf16) + [0]
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let count = GetShortPathNameW(long, &buffer, DWORD(buffer.count))
        return count > 0 ? String(decoding: buffer.prefix(Int(count)), as: UTF16.self) : path
    }
}
#endif
