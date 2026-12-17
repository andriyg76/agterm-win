import Foundation
import agtermCore

/// ServerSelfUpdate is the host-free part of `agterm-server update` (#609): whether agterm-win's latest release is newer
/// than this server, and which of its archives this host takes.
public enum ServerSelfUpdate {
    public enum Platform: String, Sendable {
        case linux, windows
    }

    public enum Plan: Equatable, Sendable {
        case upToDate(installed: String, latest: String)
        case update(installed: String, latest: String, asset: String, archive: URL, checksums: URL)
        case refuse(String)
    }

    /// serverVersion is the server a release `vX.Y.Z` ships.
    public static func serverVersion(release: String) -> String { release + "-agw" }

    /// isNewer compares `x.y.z` first. At the same base a release's own `-agw` is newer than an intermediate
    /// `-agw.preN` or `-agw.N`: server-release.yml numbers those from the patch after the last release, so they precede it.
    public static func isNewer(_ offered: String, than installed: String) -> Bool {
        let (offeredBase, offeredSuffix) = split(offered), (installedBase, installedSuffix) = split(installed)
        guard offeredBase != installedBase else { return offeredSuffix == "agw" && installedSuffix != "agw" }
        return ReleaseFeed.isNewer(offeredBase, than: installedBase)
    }

    private static func split(_ version: String) -> (base: String, suffix: String?) {
        guard let dash = version.firstIndex(of: "-") else { return (version, nil) }
        return (String(version[..<dash]), String(version[version.index(after: dash)...]))
    }

    /// assetName is the archive `package-server.ps1` (Windows) or `server-package.sh` (Linux) names.
    public static func assetName(version: String, platform: Platform, architecture: String) -> String {
        switch platform {
        case .linux: ServerInstall.assetName(version: version, architecture: architecture)
        case .windows: "agterm-server-\(version)-windows-\(architecture).zip"
        }
    }

    /// refusal is why this copy may not update itself, before anything is downloaded: a development build has no release
    /// to compare with, and a package manager's copy (the `channel` file #610's installers write) updates through it.
    public static func refusal(installed: String, channel: String?) -> String? {
        if installed == "0.0.0" {
            return "a development build does not update itself; scripts/install-server.sh installs one from a source tree"
        }
        guard let word = channel?.split(whereSeparator: \.isWhitespace).first?.lowercased(),
              !["github", "zip"].contains(word) else { return nil }
        return "this agterm-server was installed with \(word); update it there"
    }

    public static func plan(installed: String, release: ReleaseFeed.Release, platform: Platform, architecture: String) -> Plan {
        let latest = serverVersion(release: release.version)
        guard isNewer(latest, than: installed) else { return .upToDate(installed: installed, latest: latest) }
        let asset = assetName(version: latest, platform: platform, architecture: architecture)
        guard let archive = release.assets[asset], let checksums = release.assets[ServerInstall.checksumFile] else {
            return .refuse("release v\(release.version) has no \(asset) with its \(ServerInstall.checksumFile)")
        }
        return .update(installed: installed, latest: latest, asset: asset, archive: archive, checksums: checksums)
    }
}
