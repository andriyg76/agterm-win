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

    public var aboutText: String { aboutTitle + "\n" + aboutDetails }

    public var aboutTitle: String { "agterm for Windows" }

    public var aboutDetails: String {
        var lines = ["Version \(version)" + (agtermVersion.map { " (agterm \($0))" } ?? "")]
        if let buildDate { lines.append("Built \(buildDate)") }
        if let branch { lines.append("Branch \(branch)") }
        if let pullRequest { lines.append("PR #\(pullRequest)") }
        return lines.joined(separator: "\n")
    }

    /// aboutLinks are About's link buttons; Licenses opens the install's `licenses` folder when there is one.
    public static func aboutLinks(licensesFolder: String?) -> [(label: String, target: String)] {
        [("Website", "https://agterm-win.gushuley.com"),
         ("GitHub", "https://github.com/andriyg76/agterm-win"),
         ("Licenses", licensesFolder ?? "https://github.com/andriyg76/agterm-win/blob/windows-port/LICENSE")]
    }
}
