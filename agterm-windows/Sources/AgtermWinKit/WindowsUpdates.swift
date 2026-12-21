import Foundation
import agtermCore

/// WindowsUpdates is Help ▸ Check for Updates… and the scheduled check on Windows, which stand in for Sparkle: the install
/// channel decides where a new version comes from and what installing it does.
public enum WindowsUpdates {
    /// Channel is how this copy was installed, marked at install time; a build with none has no updater, as a Mac build
    /// without a feed has none.
    public enum Channel: String, Sendable, CaseIterable {
        case github, winget, choco, scoop, zip, store

        /// read is the channel file beside agterm.exe (`{app}\channel` from the installer, `channel` in the portable
        /// zip); a packaged copy is the Store's whatever the file says.
        public static func read(_ text: String?, packaged: Bool) -> Channel? {
            if packaged { return .store }
            guard let word = text?.split(whereSeparator: \.isWhitespace).first else { return nil }
            return Channel(rawValue: word.lowercased())
        }

        /// installLine is About's line naming how this copy was installed.
        public var installLine: String {
            switch self {
            case .store: "Installed from Microsoft Store"
            case .winget: "Installed with winget"
            case .choco: "Installed with Chocolatey"
            case .scoop: "Installed with Scoop"
            case .github: "Installed with the GitHub installer"
            case .zip: "Portable zip"
            }
        }

        /// page is About's link to where this copy of `version` came from.
        public func page(version: String) -> (label: String, target: String) {
            switch self {
            case .store: ("Microsoft Store", "https://apps.microsoft.com/detail/9N0DD68BCXZX")
            case .winget: ("winget", "https://github.com/microsoft/winget-pkgs/tree/master/manifests/a/andriyg76/agterm-win")
            case .choco: ("Chocolatey", "https://community.chocolatey.org/packages/agterm-win")
            case .scoop: ("Scoop", "https://github.com/andriyg76/scoop-bucket")
            case .github, .zip: ("Release", "https://github.com/andriyg76/agterm-win/releases/tag/v\(version)")
            }
        }

        /// asksStore is whether the Store, not GitHub, reports the new version.
        public var asksStore: Bool { self == .store }
    }

    /// feed is GitHub's latest release of this fork, which leaves out patches of an older `release/v*` line.
    public static let feed = URL(string: "https://api.github.com/repos/andriyg76/agterm-win/releases/latest")!
    public static let wingetCommand = "winget upgrade andriyg76.agterm-win"
    public static let chocoCommand = "choco upgrade agterm-win"
    public static let scoopCommand = "scoop update agterm-win"
    /// checkInterval is Sparkle's default, a day.
    public static let checkInterval: TimeInterval = 24 * 60 * 60

    /// Release is what the feed offers: its version, its page, and each architecture's installer and checksum file.
    public struct Release: Equatable, Sendable {
        public let version: String
        public let page: URL
        public let assets: [String: URL]

        public init(version: String, page: URL, assets: [String: URL]) {
            self.version = version
            self.page = page
            self.assets = assets
        }

        /// installer is the setup.exe release.ps1 names for `arch` (`x64`, `arm64`).
        public func installer(arch: String) -> (name: String, url: URL)? {
            let name = "agterm-win-\(version)-\(arch)-setup.exe"
            return assets[name].map { (name, $0) }
        }

        /// checksum is the installer's `.sha256`, one line naming its digest.
        public func checksum(arch: String) -> URL? { installer(arch: arch).flatMap { assets[$0.name + ".sha256"] } }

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

    /// Action is what the update dialog's first button does on this channel.
    public enum Action: Equatable, Sendable {
        /// install downloads `installer`, checks it against `checksum` and runs its wizard.
        case install(installer: URL, name: String, checksum: URL)
        /// command copies the package manager's upgrade line.
        case command(String)
        /// page opens the release on GitHub.
        case page(URL)
        /// store installs through the Store.
        case store

        public var button: String {
            switch self {
            case .install, .store: "Install Update"
            case .command: "Copy Command"
            case .page: "Open Release Page"
            }
        }
    }

    /// action is the channel's way to the new version; a release without this architecture's installer sends the github
    /// channel to its page.
    public static func action(channel: Channel, release: Release, arch: String) -> Action {
        switch channel {
        case .store: return .store
        case .winget: return .command(wingetCommand)
        case .choco: return .command(chocoCommand)
        case .scoop: return .command(scoopCommand)
        case .zip: return .page(release.page)
        case .github:
            guard let installer = release.installer(arch: arch), let checksum = release.checksum(arch: arch) else { return .page(release.page) }
            return .install(installer: installer.url, name: installer.name, checksum: checksum)
        }
    }

    /// Answer is the update dialog's button.
    public enum Answer: Equatable, Sendable {
        case act, later, skip
    }

    /// dialogButtons are Sparkle's three: the channel's action, Remind Me Later and Skip This Version.
    public static func dialogButtons(_ action: Action) -> [String] { [action.button, "Remind Me Later", "Skip This Version"] }

    public static func answer(button index: Int) -> Answer {
        switch index {
        case 0: .act
        case 2: .skip
        default: .later
        }
    }

    /// availableLine names an offer, in the update dialog and in About.
    public static func availableLine(version: String) -> String { "agterm-win \(version) is available" }

    /// aboutButton is About's button for an offer waiting; it brings up the offer's update dialog.
    public static func aboutButton(version: String) -> String { "Update to \(version)…" }

    /// dialogText is the dialog's instruction and content; a command is spelled out, as there is no other place to read it.
    public static func dialogText(version: String, current: String, action: Action) -> (instruction: String, content: String) {
        let instruction = availableLine(version: version)
        var content = "You have agterm-win \(current)."
        if case .command(let line) = action { content += " Update it from a shell with:\n\n\(line)" }
        return (instruction, content)
    }

    public static let upToDate = "You're up to date!"

    public static func upToDateText(current: String) -> String {
        "agterm-win \(current) is currently the newest version available."
    }

    /// checksumMatches reads a `.sha256` file, `<digest>  <name>` or the digest alone, against the downloaded file's digest.
    public static func checksumMatches(_ file: String, digest: String) -> Bool {
        guard let recorded = file.split(whereSeparator: \.isWhitespace).first else { return false }
        return recorded.lowercased() == digest.lowercased()
    }
}

/// UpdateSettings are Sparkle's defaults in `native.json`: whether a launch came before (the second one asks about
/// automatic checks), the answer, the last check, and the version skipped.
public struct UpdateSettings: Codable, Equatable, Sendable {
    public var launchedBefore = false
    /// automaticChecks is nil until the user answers.
    public var automaticChecks: Bool?
    /// lastCheck is epoch seconds, nil before the first check.
    public var lastCheck: Double?
    public var skippedVersion: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        launchedBefore = try container.decodeIfPresent(Bool.self, forKey: .launchedBefore) ?? false
        automaticChecks = try container.decodeIfPresent(Bool.self, forKey: .automaticChecks)
        lastCheck = try container.decodeIfPresent(Double.self, forKey: .lastCheck)
        skippedVersion = try container.decodeIfPresent(String.self, forKey: .skippedVersion)
    }

    /// asksPermission is the second launch's question, as Sparkle asks it.
    public var asksPermission: Bool { launchedBefore && automaticChecks == nil }

    /// checkDue is a scheduled check owed at `now`.
    public func checkDue(now: Double) -> Bool {
        guard automaticChecks == true else { return false }
        guard let lastCheck else { return true }
        return now - lastCheck >= WindowsUpdates.checkInterval || now < lastCheck
    }

    /// offers is whether a find is shown: a version the user skipped is offered again only by Check for Updates….
    public func offers(_ version: String, userInitiated: Bool) -> Bool { userInitiated || version != skippedVersion }

    public func status(channel: WindowsUpdates.Channel) -> ControlUpdateStatus {
        ControlUpdateStatus(automaticChecks: automaticChecks == true, lastCheck: lastCheck, channel: channel.rawValue)
    }
}
