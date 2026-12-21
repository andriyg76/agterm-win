import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct WindowsUpdatesTests {
    private let release = WindowsUpdates.Release(
        version: "0.45.3", page: URL(string: "https://github.com/andriyg76/agterm-win/releases/tag/v0.45.3")!,
        assets: ["agterm-win-0.45.3-x64-setup.exe": URL(string: "https://example.test/x64.exe")!,
                 "agterm-win-0.45.3-x64-setup.exe.sha256": URL(string: "https://example.test/x64.exe.sha256")!,
                 "agterm-win-0.45.3-arm64-setup.exe": URL(string: "https://example.test/arm64.exe")!])

    @Test func theChannelFileNamesTheChannelAndAPackageIsTheStores() {
        #expect(WindowsUpdates.Channel.read("winget\r\n", packaged: false) == .winget)
        #expect(WindowsUpdates.Channel.read("ZIP", packaged: false) == .zip)
        #expect(WindowsUpdates.Channel.read("github", packaged: true) == .store)
        #expect(WindowsUpdates.Channel.read(nil, packaged: false) == nil)
        #expect(WindowsUpdates.Channel.read("", packaged: false) == nil)
        #expect(WindowsUpdates.Channel.read("scoop", packaged: false) == .scoop)
    }

    @Test func aReleaseIsReadFromGitHubsJSON() throws {
        let json = #"""
        {"tag_name": "v0.45.3", "html_url": "https://github.com/andriyg76/agterm-win/releases/tag/v0.45.3",
         "assets": [{"name": "agterm-win-0.45.3-x64-setup.exe", "browser_download_url": "https://example.test/x64.exe"},
                    {"name": "agterm-win-0.45.3-x64-setup.exe.sha256", "browser_download_url": "https://example.test/x64.exe.sha256"}]}
        """#
        let parsed = try #require(WindowsUpdates.Release.parse(Data(json.utf8)))
        #expect(parsed.version == "0.45.3" && parsed.installer(arch: "x64")?.url.absoluteString == "https://example.test/x64.exe")
        #expect(parsed.checksum(arch: "x64")?.absoluteString == "https://example.test/x64.exe.sha256")
        #expect(parsed.installer(arch: "arm64") == nil)
        #expect(WindowsUpdates.Release.parse(Data(#"{"tag_name": "nightly", "html_url": "https://x.test"}"#.utf8)) == nil)
        #expect(WindowsUpdates.Release.parse(Data("not json".utf8)) == nil)
    }

    @Test func onlyALaterVersionIsNewer() {
        #expect(WindowsUpdates.isNewer("0.45.3", than: "0.45.2"))
        #expect(WindowsUpdates.isNewer("0.46.1", than: "0.45.10"))
        #expect(WindowsUpdates.isNewer("0.44.1013", than: "0.44.1012"))
        #expect(!WindowsUpdates.isNewer("0.45.3.0", than: "0.45.3"))
        #expect(!WindowsUpdates.isNewer("0.45.2", than: "0.45.3"))
        #expect(!WindowsUpdates.isNewer("0.45.3", than: "dev"))
        #expect(WindowsUpdates.isNewer("0.44.1013", than: "0.44.0-agw.1"))
        #expect(WindowsUpdates.isNewer("0.44.0-agw.2", than: "0.44.0-agw.1"))
    }

    @Test func eachChannelHasItsOwnWayToTheNewVersion() {
        #expect(WindowsUpdates.action(channel: .github, release: release, arch: "x64")
            == .install(installer: URL(string: "https://example.test/x64.exe")!, name: "agterm-win-0.45.3-x64-setup.exe",
                        checksum: URL(string: "https://example.test/x64.exe.sha256")!))
        // no checksum for arm64, so its installer is not run unchecked
        #expect(WindowsUpdates.action(channel: .github, release: release, arch: "arm64") == .page(release.page))
        #expect(WindowsUpdates.action(channel: .winget, release: release, arch: "x64") == .command("winget upgrade andriyg76.agterm-win"))
        #expect(WindowsUpdates.action(channel: .choco, release: release, arch: "x64") == .command("choco upgrade agterm-win"))
        #expect(WindowsUpdates.action(channel: .zip, release: release, arch: "x64") == .page(release.page))
        #expect(WindowsUpdates.action(channel: .store, release: release, arch: "x64") == .store)
    }

    @Test func theDialogOffersSparklesThreeAnswers() {
        #expect(WindowsUpdates.dialogButtons(.store) == ["Install Update", "Remind Me Later", "Skip This Version"])
        #expect(WindowsUpdates.dialogButtons(.command("x")).first == "Copy Command")
        #expect(WindowsUpdates.dialogButtons(.page(release.page)).first == "Open Release Page")
        #expect([0, 1, 2].map(WindowsUpdates.answer(button:)) == [.act, .later, .skip])
        let text = WindowsUpdates.dialogText(version: "0.45.3", current: "0.45.2", action: .command(WindowsUpdates.wingetCommand))
        #expect(text.instruction == "agterm-win 0.45.3 is available" && text.content.hasSuffix("\n\nwinget upgrade andriyg76.agterm-win"))
    }

    @Test func aChecksumFileMatchesItsDigestInAnyCase() {
        #expect(WindowsUpdates.checksumMatches("ABCDEF  agterm-win-0.45.3-x64-setup.exe\n", digest: "abcdef"))
        #expect(WindowsUpdates.checksumMatches("abcdef", digest: "ABCDEF"))
        #expect(!WindowsUpdates.checksumMatches("abcdee  file", digest: "abcdef"))
        #expect(!WindowsUpdates.checksumMatches("", digest: "abcdef"))
    }

    @Test func theSecondLaunchAsksAndAnAnswerKeepsADailySchedule() throws {
        var settings = UpdateSettings()
        #expect(!settings.asksPermission && !settings.checkDue(now: 1000))
        settings.launchedBefore = true
        #expect(settings.asksPermission)
        settings.automaticChecks = false
        #expect(!settings.asksPermission && !settings.checkDue(now: 1000))
        settings.automaticChecks = true
        #expect(settings.checkDue(now: 1000))
        settings.lastCheck = 1000
        #expect(!settings.checkDue(now: 1000 + WindowsUpdates.checkInterval - 1) && settings.checkDue(now: 1000 + WindowsUpdates.checkInterval))
        #expect(settings.checkDue(now: 999))
        #expect(settings.status(channel: .winget) == ControlUpdateStatus(automaticChecks: true, lastCheck: 1000, channel: "winget"))
        let decoded = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"updates": {"automaticChecks": true}}"#.utf8))
        #expect(decoded.updates.automaticChecks == true && !decoded.updates.launchedBefore)
        #expect(try JSONDecoder().decode(NativeSettings.self, from: Data("{}".utf8)).updates == UpdateSettings())
    }

    @Test func aSkippedVersionComesBackOnlyFromTheMenu() {
        var settings = UpdateSettings()
        settings.skippedVersion = "0.45.3"
        #expect(!settings.offers("0.45.3", userInitiated: false) && settings.offers("0.45.3", userInitiated: true))
        #expect(settings.offers("0.45.4", userInitiated: false))
    }
}
