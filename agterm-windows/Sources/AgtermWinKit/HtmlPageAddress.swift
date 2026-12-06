import Foundation
import agtermCore

/// HtmlPageAddress is where an HTML file page loads from: a per-page https origin the app answers itself, so every file
/// the page asks for passes its grant, as agterm-linux's `agterm-file` and `agterm-page` schemes do. A `file://` load lets
/// WebView2 read the page's whole folder and beyond, whatever `--cwd` says.
public enum HtmlPageAddress {
    static let domain = "agterm-page.invalid"

    /// url is `path` (a Windows path for a local page, a POSIX one for a server's) on page `id`'s origin.
    public static func url(page id: UUID, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = host(id)
        let slashed = path.replacingOccurrences(of: "\\", with: "/")
        components.path = slashed.hasPrefix("/") ? slashed : "/" + slashed
        return components.url
    }

    /// path is the file `address` asks for on page `id`'s origin, nil for any other address.
    public static func path(of address: String, page id: UUID) -> String? {
        guard let components = URLComponents(string: address), components.scheme == "https",
              components.host?.lowercased() == host(id) else { return nil }
        let path = components.path
        // `/C:/x` is the Windows path `C:/x`
        return isWindowsPath(String(path.dropFirst())) ? String(path.dropFirst()) : path
    }

    /// isWindowsPath tells a local page's `C:/x` from a server's `/x`.
    public static func isWindowsPath(_ path: String) -> Bool {
        path.count >= 2 && path.first?.isLetter == true && path.dropFirst().first == ":"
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
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    // Windows paths compare without case, as NTFS names do
    private static func components(_ path: String) -> [String] {
        URL(fileURLWithPath: path).pathComponents.map { $0.lowercased() }
    }
}
