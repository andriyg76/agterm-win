import AgtermWinKit
import Foundation
import Testing

struct AppBuildInfoTests {
    @Test func packagedReleaseShowsItsVersionUpstreamAndBuildDate() throws {
        let data = Data(#"{"version":"0.44.2","agtermVersion":"0.44.1","buildDate":"2026-11-26T14:00:00Z"}"#.utf8)
        let info = try JSONDecoder().decode(AppBuildInfo.self, from: data)
        #expect(info.aboutText(channel: .winget) == "agterm for Windows\nVersion 0.44.2 (agterm 0.44.1)\nInstalled with winget\nBuilt 2026-11-26T14:00:00Z")
    }

    @Test func identityFromBeforeTheUpstreamFieldStillDecodes() throws {
        let data = Data(#"{"version":"0.44.1.7","buildDate":"2026-11-26T14:00:00Z"}"#.utf8)
        let info = try JSONDecoder().decode(AppBuildInfo.self, from: data)
        #expect(info.aboutText(channel: .zip) == "agterm for Windows\nVersion 0.44.1.7\nPortable zip\nBuilt 2026-11-26T14:00:00Z")
    }

    @Test func ciIdentityShowsTheHeadBranchAndPullRequest() throws {
        let data = Data(#"{"version":"0.44.1","agtermVersion":"0.44.1","buildDate":"2026-11-26T14:00:00Z","branch":"fix/menu","pullRequest":123}"#.utf8)
        let info = try JSONDecoder().decode(AppBuildInfo.self, from: data)
        #expect(info.aboutText(channel: nil).contains("Branch fix/menu\nPR #123"))
    }

    @Test func sourceBuildShowsTheUpstreamVersionWithoutInventingCiIdentity() {
        let info = AppBuildInfo(version: "0.44.1", agtermVersion: "0.44.1", buildDate: nil)
        #expect(info.aboutText(channel: nil) == "agterm for Windows\nVersion 0.44.1 (agterm 0.44.1)\nDevelopment build")
    }

    @Test func sidebarVisibilitySurvivesSaveAndOldSettingsRemainVisible() throws {
        #expect(try JSONDecoder().decode(NativeSettings.self, from: Data("{}".utf8)).sidebarVisible)
        var settings = NativeSettings()
        settings.sidebarVisible = false
        settings.sidebarWidthPoints = 300
        let restored = try JSONDecoder().decode(NativeSettings.self, from: JSONEncoder().encode(settings))
        #expect(!restored.sidebarVisible)
        #expect(restored.sidebarWidthPoints == 300)
    }

    @Test func aboutNamesEachInstallChannelInPlainWords() {
        let info = AppBuildInfo(version: "0.45.0", agtermVersion: nil, buildDate: nil)
        #expect(WindowsUpdates.Channel.allCases.map { info.aboutDetails(channel: $0) } == [
            "Version 0.45.0\nInstalled with the GitHub installer", "Version 0.45.0\nInstalled with winget",
            "Version 0.45.0\nInstalled with Chocolatey", "Version 0.45.0\nPortable zip", "Version 0.45.0\nInstalled from Microsoft Store",
        ])
    }

    @Test func aboutLinksOpenTheInstalledLicensesOrTheRepositoryLicense() {
        #expect(AppBuildInfo.aboutLinks(licensesFolder: #"C:\agterm\licenses"#, channel: .zip).last?.target == #"C:\agterm\licenses"#)
        #expect(AppBuildInfo.aboutLinks(licensesFolder: nil, channel: .zip).last?.target.hasSuffix("/LICENSE") == true)
    }

    @Test func everyInstallChannelLinksTheStorePageAndADevelopmentBuildDoesNot() {
        for channel in WindowsUpdates.Channel.allCases {
            let links = AppBuildInfo.aboutLinks(licensesFolder: nil, channel: channel)
            #expect(links.map(\.label) == ["Website", "GitHub", "Microsoft Store", "Licenses"])
            #expect(links[2].target == "https://apps.microsoft.com/detail/9N0DD68BCXZX")
        }
        #expect(AppBuildInfo.aboutLinks(licensesFolder: nil, channel: nil).map(\.label) == ["Website", "GitHub", "Licenses"])
    }
}
