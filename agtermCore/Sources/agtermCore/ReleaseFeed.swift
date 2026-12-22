import Foundation

/// ReleaseFeed is the fork's GitHub release feed, read by agterm-win's updater and by `agterm-server update` (#609).
public enum ReleaseFeed {
    /// feed is GitHub's latest release of this fork, which leaves out patches of an older `release/v*` line.
    public static let feed = URL(string: "https://api.github.com/repos/andriyg76/agterm-win/releases/latest")!

    /// Release is what the feed offers: its version, its page, and its assets by name.
    public struct Release: Equatable, Sendable {
        public let version: String
        public let page: URL
        public let assets: [String: URL]

        public init(version: String, page: URL, assets: [String: URL]) {
            self.version = version
            self.page = page
            self.assets = assets
        }

        /// parse reads GitHub's release JSON; the tag is `v<version>`.
        public static func parse(_ data: Data) -> Release? {
            struct Asset: Decodable {
                let name: String
                let browser_download_url: URL
            }
            struct Payload: Decodable {
                let tag_name: String
                let html_url: URL
                let assets: [Asset]?
            }
            guard let payload = try? JSONDecoder().decode(Payload.self, from: data) else { return nil }
            let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
            guard Version(version) != nil else { return nil }
            let assets = Dictionary((payload.assets ?? []).map { ($0.name, $0.browser_download_url) }) { first, _ in first }
            return Release(version: version, page: payload.html_url, assets: assets)
        }
    }

    /// Version compares dotted numbers part by part, a missing part counting as 0, so the Store's `0.45.3.0` equals `0.45.3`.
    public struct Version: Comparable, Sendable {
        let parts: [Int]

        /// A fork suffix such as `-agw.1` counts by its numbers, so a dev stage of 0.44.0-agw.1 is older than 0.44.1013.
        public init?(_ text: String) {
            let parts = text.split(whereSeparator: { $0 == "." || $0 == "-" }).compactMap { Int($0) }
            guard !parts.isEmpty, parts.allSatisfy({ $0 >= 0 }) else { return nil }
            self.parts = parts
        }

        public static func < (lhs: Version, rhs: Version) -> Bool {
            for index in 0..<max(lhs.parts.count, rhs.parts.count) {
                let left = index < lhs.parts.count ? lhs.parts[index] : 0, right = index < rhs.parts.count ? rhs.parts[index] : 0
                if left != right { return left < right }
            }
            return false
        }

        public static func == (lhs: Version, rhs: Version) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
    }

    /// isNewer is whether `offered` is a later version than `current`; an unreadable one is never offered.
    public static func isNewer(_ offered: String, than current: String) -> Bool {
        guard let offered = Version(offered), let current = Version(current) else { return false }
        return current < offered
    }

    /// checksumMatches reads a `.sha256` file, `<digest>  <name>` or the digest alone, against the downloaded file's digest.
    public static func checksumMatches(_ file: String, digest: String) -> Bool {
        guard let recorded = file.split(whereSeparator: \.isWhitespace).first else { return false }
        return recorded.lowercased() == digest.lowercased()
    }
}
