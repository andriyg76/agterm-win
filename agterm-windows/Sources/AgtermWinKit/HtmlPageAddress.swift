import Foundation
import agtermCore
#if os(Windows)
import func WinSDK.GetLongPathNameW
import typealias WinSDK.DWORD
import typealias WinSDK.WCHAR
#endif

/// HtmlPageAddress is where an HTML file page loads from: a per-page https origin the app answers itself, so every file
/// the page asks for passes its grant, as agterm-linux's `agterm-file` and `agterm-page` schemes do. A `file://` load lets
/// WebView2 read the page's whole folder and beyond, whatever `--cwd` says.
public enum HtmlPageAddress {
    static let domain = "agterm-page.invalid"

    /// url is `path` (a Windows path for a local page, a server's wire path) on page `id`'s origin.
    public static func url(page id: UUID, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host(id)
        components.path = WirePath.wire(windows: path)
        return components.url
    }

    /// path is the wire path of the file `address` asks for on page `id`'s origin, nil for any other address.
    public static func path(of address: String, page id: UUID) -> String? {
        guard let components = URLComponents(string: address), components.scheme == "https",
              components.host?.lowercased() == host(id) else { return nil }
        return components.path
    }

    static func host(_ id: UUID) -> String { id.uuidString.lowercased() + "." + domain }

    /// localFile is the file a local page with `source` may read for `requested`, nil when its grant refuses it: without
    /// a grant the page's own file only, with one a file strictly inside it (`RemotePageResources.resolve`'s rule).
    public static func localFile(_ requested: String, source: HtmlSource) -> String? {
        guard case .file(let page, let grantRoot) = source else { return nil }
        let file = real(requested)
        let parts = components(file)
        guard let grantRoot else { return parts == components(real(page)) ? file : nil }
        let root = components(real(grantRoot))
        return parts.count > root.count && parts.starts(with: root) ? file : nil
    }

    private static func real(_ path: String) -> String {
        longForm(URL(fileURLWithPath: path).standardizedFileURL).resolvingSymlinksInPath().path
    }

    /// longForm spells `url`'s longest existing ancestor with its long names, so an 8.3 `ANDRIJ~1` in a file that does
    /// not exist yet matches the long name `resolvingSymlinksInPath` gives the grant root (#805).
    private static func longForm(_ url: URL) -> URL {
        #if os(Windows)
        var ancestor = url, rest: [String] = []
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return url }
            rest.insert(ancestor.lastPathComponent, at: 0)
            ancestor = parent
        }
        let short = Array(ancestor.withUnsafeFileSystemRepresentation { String(cString: $0!) }.utf16) + [0]
        var long = [WCHAR](repeating: 0, count: 32_768)
        let count = GetLongPathNameW(short, &long, DWORD(long.count))
        guard count > 0, Int(count) < long.count else { return url }
        return rest.reduce(URL(fileURLWithPath: String(decoding: long.prefix(Int(count)), as: UTF16.self))) {
            $0.appendingPathComponent($1)
        }
        #else
        return url
        #endif
    }

    // Windows paths compare without case, as NTFS names do
    private static func components(_ path: String) -> [String] {
        URL(fileURLWithPath: path).pathComponents.map { $0.lowercased() }
    }
}
