import Foundation

/// Windows package identity: agterm-win's own version and the upstream agterm release it is locked to.
public struct AppBuildInfo: Codable, Equatable, Sendable {
    public let version: String
    public let agtermVersion: String?
    public let buildDate: String?
    public let branch: String?
    public let pullRequest: Int?

    public init(version: String, agtermVersion: String?, buildDate: String?, branch: String? = nil, pullRequest: Int? = nil) {
        self.version = version
        self.agtermVersion = agtermVersion
        self.buildDate = buildDate
        self.branch = branch
        self.pullRequest = pullRequest
    }

    public func aboutText(channel: WindowsUpdates.Channel?, offered: String? = nil) -> String {
        aboutTitle + "\n" + aboutDetails(channel: channel, offered: offered)
    }

    public var aboutTitle: String { L10n.t("about.title") }

    /// aboutDetails names the version, how it was installed and an update the last check found (`offered`).
    public func aboutDetails(channel: WindowsUpdates.Channel?, offered: String? = nil) -> String {
        var lines = [agtermVersion.map { L10n.t("about.versionOf", ["version": version, "agterm": $0]) } ?? L10n.t("about.version", ["version": version]),
                     channel?.installLine ?? L10n.t("about.development")]
        if let offered { lines.append(WindowsUpdates.availableLine(version: offered)) }
        if let buildDate { lines.append(L10n.t("about.built", ["date": buildDate])) }
        if let branch { lines.append(L10n.t("about.branch", ["branch": branch])) }
        if let pullRequest { lines.append("PR #\(pullRequest)") }
        return lines.joined(separator: "\n")
    }

    /// aboutLinks are About's link buttons: the install channel's own page, none for a development build;
    /// Licenses opens the install's `licenses` folder when there is one.
    public func aboutLinks(licensesFolder: String?, channel: WindowsUpdates.Channel?) -> [(label: String, target: String)] {
        var links: [(label: String, target: String)] = [(L10n.t("about.website"), "https://agterm-win.gushuley.com"),
                                                         ("GitHub", "https://github.com/andriyg76/agterm-win")]
        if let channel { links.append(channel.page(version: version)) }
        links.append((L10n.t("about.licenses"), licensesFolder ?? "https://github.com/andriyg76/agterm-win/blob/windows-port/LICENSE"))
        return links
    }
}
