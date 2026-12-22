import Foundation

/// ServerUpdate is what `agterm-server update` decides from the fork's latest release (#609). A release `vX.Y.Z` ships the
/// server as `X.Y.Z-agw`, which is newer than a lower base and than an intermediate `X.Y.Z-agw.preN` or `X.Y.Z-agw.N`.
public enum ServerUpdate {
    public enum Platform: String, Sendable {
        case linux, windows

        var archive: String { self == .linux ? "tar.gz" : "zip" }
    }

    public enum Decision: Equatable, Sendable {
        case upToDate(installed: String, latest: String)
        case update(from: String, to: String)
        case refused(String)
    }

    /// serverVersion is the server version a release of agterm-win ships.
    public static func serverVersion(release: String) -> String { "\(release)-agw" }

    /// assetName is the release asset `scripts/server-package.sh` and `package-server.ps1` name for this host.
    public static func assetName(serverVersion: String, platform: Platform, architecture: String) -> String {
        "agterm-server-\(serverVersion)-\(platform.rawValue)-\(architecture).\(platform.archive)"
    }

    /// managerLine is how a copy a package manager or the installer owns updates, by its `channel` file's first word (#610).
    public static func managerLine(channel: String) -> String {
        switch channel.lowercased() {
        case "winget": "winget upgrade andriyg76.agterm-server"
        case "choco": "choco upgrade agterm-server"
        case "scoop": "scoop update agterm-server"
        case "inno": "the new release's installer, from https://github.com/andriyg76/agterm-win/releases/latest"
        default: "the tool it names"
        }
    }

    /// decide refuses a development build and a copy that a `channel` file says something else updates, naming its
    /// command, and never offers a downgrade.
    public static func decide(installed: String, release: String, channel: String?) -> Decision {
        if let channel = channel?.split(whereSeparator: \.isWhitespace).first.map(String.init), !channel.isEmpty {
            return .refused("this agterm-server was installed with \(channel.lowercased()); update it with \(managerLine(channel: channel))")
        }
        let latest = serverVersion(release: release)
        guard let have = base(installed), have != [0, 0, 0] else {
            return .refused("a development build (\(installed)) does not update itself")
        }
        guard let offered = base(latest) else { return .refused("the latest release \(release) has no readable version") }
        if offered.lexicographicallyPrecedes(have) { return .upToDate(installed: installed, latest: latest) }
        if have.lexicographicallyPrecedes(offered) || isIntermediate(installed) { return .update(from: installed, to: latest) }
        return .upToDate(installed: installed, latest: latest)
    }

    /// base is a version's `X.Y.Z`, missing parts as 0.
    static func base(_ version: String) -> [Int]? {
        let head = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = head.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        let numbers = parts.compactMap { $0 }
        return Array((numbers + [0, 0, 0]).prefix(3))
    }

    /// isIntermediate is a build between releases: anything after `-agw`, such as `.pre1` or `.2`.
    static func isIntermediate(_ version: String) -> Bool {
        guard let dash = version.firstIndex(of: "-") else { return false }
        return version[version.index(after: dash)...] != "agw"
    }
}
