import AgtermWinKit
import Foundation
import Testing

struct NativeSettingsTests {
    private let url = FileManager.default.temporaryDirectory.appendingPathComponent("native-settings-\(UUID().uuidString).json")

    @Test func welcomeChoiceSurvivesRelaunch() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{}".utf8).write(to: url)
        var settings = NativeSettings.load(from: url)
        #expect(settings.installAgentHooks == nil)
        #expect(settings.lastOnboardingStep == nil)
        for choice in [false, true] {
            settings.lastOnboardingStep = choice ? 42 : 0
            settings.installAgentHooks = choice
            try settings.save(to: url)
            #expect(NativeSettings.load(from: url) == settings)
        }
    }

    @Test func savedSettingsLoadBack() throws {
        var settings = NativeSettings()
        settings.fontPoints = 14
        settings.sidebarWidthPoints = 280
        settings.sidebarTint = 12
        settings.noticeBarPosition = .bottom
        settings.frame = .init(left: 10, top: 20, right: 1210, bottom: 820)
        settings.maximized = true
        settings.fullscreen = true
        settings.defaultProfile = "WSL Ubuntu"
        settings.serverLaunch = ["Ubuntu": .atLaunch, "Debian": .manual]
        settings.blockedStatusSound = "Reminder"
        settings.phoneIdleMinutes = 10
        try settings.save(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(NativeSettings.load(from: url) == settings)
    }

    // umputun/agterm#1211 (#627): only a file that gave its restore mode may let the launch reap end Live shells
    @Test func loadCheckedSaysWhetherTheFileGaveItsRestoreMode() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(NativeSettings.loadChecked(from: url).restoreModeKnown)
        try Data(#"{"general": {"restoreMode": "live"}}"#.utf8).write(to: url)
        let live = NativeSettings.loadChecked(from: url)
        #expect(live.restoreModeKnown && live.settings.general.restoreMode == .live)
        try Data(#"{"general": {"restoreMode": "someday"}}"#.utf8).write(to: url)
        #expect(!NativeSettings.loadChecked(from: url).restoreModeKnown)
        try Data("{ not json".utf8).write(to: url)
        let broken = NativeSettings.loadChecked(from: url)
        #expect(!broken.restoreModeKnown && broken.settings.general.restoreMode == .none)
        try Data(#"{"fontPoints": 13}"#.utf8).write(to: url)
        #expect(NativeSettings.loadChecked(from: url).restoreModeKnown)
    }

    @Test func aBackupNeverReplacesAnEarlierOne() throws {
        let first = URL(fileURLWithPath: url.path + ".bak"), second = URL(fileURLWithPath: url.path + ".bak.2")
        defer { [url, first, second].forEach { try? FileManager.default.removeItem(at: $0) } }
        try Data("{ first".utf8).write(to: url)
        #expect(try NativeSettings.backUp(url) == first)
        try Data("{ second".utf8).write(to: url)
        #expect(try NativeSettings.backUp(url) == second)
        #expect(try String(contentsOf: first, encoding: .utf8) == "{ first")
        #expect(try String(contentsOf: second, encoding: .utf8) == "{ second")
    }

    @Test func legacyLocalSessionsLoadButAreNeverSavedAgain() throws {
        try Data(#"{"localSessions": [{"title": "build", "commandLine": "cmd.exe"}], "selectedLocal": 0}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var settings = NativeSettings.load(from: url)
        #expect(settings.localSessions.count == 1 && settings.selectedLocal == 0)
        try settings.save(to: url)
        settings = NativeSettings.load(from: url)
        #expect(settings.localSessions.isEmpty && settings.selectedLocal == nil)
    }

    @Test func aLocalSessionFromAnOlderBuildLoadsWithoutANameOrFolder() throws {
        try Data(#"{"localSessions": [{"title": "Windows PowerShell", "commandLine": "powershell.exe -NoLogo"}]}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(NativeSettings.load(from: url).localSessions == [.init(title: "Windows PowerShell", commandLine: "powershell.exe -NoLogo")])
    }

    @Test func anUnknownNoticeBarPositionFallsBackToTheTop() throws {
        try Data(#"{"fontPoints": 13, "noticeBarPosition": "left"}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let settings = NativeSettings.load(from: url)
        #expect(settings.noticeBarPosition == .top && settings.fontPoints == 13)
    }

    @Test func missingOrBrokenFilesGiveTheDefaults() throws {
        #expect(NativeSettings.load(from: url) == NativeSettings())
        try Data("{not json".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(NativeSettings.load(from: url) == NativeSettings())
    }

    @Test func outOfRangeValuesFallBack() throws {
        try Data(#"{"fontPoints": 300, "frame": {"left": 50, "top": 50, "right": 10, "bottom": 900}}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let settings = NativeSettings.load(from: url)
        #expect(settings.fontPoints == NativeMenu.defaultPoints)
        #expect(settings.frame == nil)
    }

    @Test func fieldsAFileLacksKeepTheirDefaults() throws {
        try Data(#"{"fontPoints": 13}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let settings = NativeSettings.load(from: url)
        #expect(settings.fontPoints == 13 && settings.frame == nil && !settings.maximized && !settings.fullscreen
                && settings.blockedStatusSound == nil)
    }

    @Test func localSessionsDropBlankCommandsAndAStaleSelection() throws {
        try Data(#"{"localSessions": [{"title": "a", "commandLine": ""}, {"title": "b", "commandLine": "cmd.exe"}], "selectedLocal": 1}"#.utf8)
            .write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let settings = NativeSettings.load(from: url)
        #expect(settings.localSessions == [.init(title: "b", commandLine: "cmd.exe")])
        #expect(settings.selectedLocal == nil)
    }

    @Test func framesFitTheWorkArea() {
        let area = NativeSettings.Frame(left: 0, top: 0, right: 984, bottom: 1013)
        #expect(NativeSettings.Frame(left: 100, top: 50, right: 700, bottom: 550).fitted(in: area) == .init(left: 100, top: 50, right: 700, bottom: 550))
        #expect(NativeSettings.Frame(left: 8, top: 120, right: 1308, bottom: 880).fitted(in: area) == .init(left: 0, top: 120, right: 984, bottom: 880))
        #expect(NativeSettings.Frame(left: 600, top: 900, right: 1000, bottom: 1200).fitted(in: area) == .init(left: 584, top: 713, right: 984, bottom: 1013))
        #expect(NativeSettings.Frame(left: -3000, top: 0, right: -2000, bottom: 400).fitted(in: area) == .init(left: 0, top: 0, right: 1000 - 16, bottom: 400))
    }

    @Test func eachWindowKeepsItsOwnPlacement() throws {
        var settings = NativeSettings()
        let other = UUID()
        let first = NativeSettings.Placement(frame: .init(left: 0, top: 0, right: 800, bottom: 600), maximized: true)
        let second = NativeSettings.Placement(frame: .init(left: 40, top: 40, right: 840, bottom: 640), maximized: false, fullscreen: true)
        settings.setPlacement(first, for: LocalWindow.id)
        settings.setPlacement(second, for: other)
        #expect(settings.frame == first.frame && settings.maximized && !settings.fullscreen)
        try settings.save(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let loaded = NativeSettings.load(from: url)
        #expect(loaded.placement(LocalWindow.id) == first && loaded.placement(other) == second && loaded.placement(UUID()) == nil)
    }

    @Test func thePhoneInactivityTimerIsOffUnlessItIsOneOfTheChoices() {
        var settings = NativeSettings()
        #expect(settings.effectivePhoneIdleMinutes == nil)
        settings.phoneIdleMinutes = 5
        #expect(settings.effectivePhoneIdleMinutes == 5)
        settings.phoneIdleMinutes = 7
        #expect(settings.effectivePhoneIdleMinutes == nil)
    }
}
