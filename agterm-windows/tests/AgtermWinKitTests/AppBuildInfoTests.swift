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

    @Test func aboutOffersAnUpdateTheLastCheckFound() {
        let info = AppBuildInfo(version: "0.45.3", agtermVersion: nil, buildDate: nil)
        #expect(info.aboutDetails(channel: .winget, offered: "0.46.0") == "Version 0.45.3\nInstalled with winget\nagterm-win 0.46.0 is available")
        #expect(WindowsUpdates.aboutButton(version: "0.46.0") == "Update to 0.46.0…")
    }

    @Test func aboutLinksOpenTheInstalledLicensesOrTheRepositoryLicense() {
        let info = AppBuildInfo(version: "0.45.3", agtermVersion: nil, buildDate: nil)
        #expect(info.aboutLinks(licensesFolder: #"C:\agterm\licenses"#, channel: .zip).last?.target == #"C:\agterm\licenses"#)
        #expect(info.aboutLinks(licensesFolder: nil, channel: .zip).last?.target.hasSuffix("/LICENSE") == true)
    }

    @Test func eachInstallChannelLinksItsOwnPageAndADevelopmentBuildNone() {
        func links(_ channel: WindowsUpdates.Channel?) -> [String] {
            AppBuildInfo(version: "0.45.3", agtermVersion: nil, buildDate: nil).aboutLinks(licensesFolder: nil, channel: channel)
                .map { "\($0.label) \($0.target)" }
        }
        let site = "Website https://agterm-win.gushuley.com", github = "GitHub https://github.com/andriyg76/agterm-win"
        let licenses = "Licenses https://github.com/andriyg76/agterm-win/blob/windows-port/LICENSE"
        #expect(links(.store) == [site, github, "Microsoft Store https://apps.microsoft.com/detail/9N0DD68BCXZX", licenses])
        #expect(links(.winget) == [site, github, "winget https://github.com/microsoft/winget-pkgs/tree/master/manifests/a/andriyg76/agterm-win", licenses])
        #expect(links(.choco) == [site, github, "Chocolatey https://community.chocolatey.org/packages/agterm-win", licenses])
        #expect(links(.github) == [site, github, "Release https://github.com/andriyg76/agterm-win/releases/tag/v0.45.3", licenses])
        #expect(links(.zip) == links(.github))
        #expect(links(nil) == [site, github, licenses])
    }
}
