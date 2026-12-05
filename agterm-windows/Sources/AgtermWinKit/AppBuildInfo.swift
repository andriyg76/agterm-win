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

    public func aboutText(channel: WindowsUpdates.Channel?) -> String { aboutTitle + "\n" + aboutDetails(channel: channel) }

    public var aboutTitle: String { "agterm for Windows" }

    public func aboutDetails(channel: WindowsUpdates.Channel?) -> String {
        var lines = ["Version \(version)" + (agtermVersion.map { " (agterm \($0))" } ?? ""), channel?.installLine ?? "Development build"]
        if let buildDate { lines.append("Built \(buildDate)") }
        if let branch { lines.append("Branch \(branch)") }
        if let pullRequest { lines.append("PR #\(pullRequest)") }
        return lines.joined(separator: "\n")
    }

    /// aboutLinks are About's link buttons: the install channel's own page, none for a development build;
    /// Licenses opens the install's `licenses` folder when there is one.
    public func aboutLinks(licensesFolder: String?, channel: WindowsUpdates.Channel?) -> [(label: String, target: String)] {
        var links: [(label: String, target: String)] = [("Website", "https://agterm-win.gushuley.com"),
                                                         ("GitHub", "https://github.com/andriyg76/agterm-win")]
        if let channel { links.append(channel.page(version: version)) }
        links.append(("Licenses", licensesFolder ?? "https://github.com/andriyg76/agterm-win/blob/windows-port/LICENSE"))
        return links
    }
}
