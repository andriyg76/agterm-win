import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct GeneralSettingsTests {
    private let home = #"C:\Users\me"#

    @Test func aNewSessionStartsWhereSettingsSayWhileThatFolderExists() {
        var general = GeneralSettings()
        let all = { (_: String) in true }
        #expect(general.startDirectory(current: #"C:\dev"#, home: home, exists: all) == home)
        general.newSessionDirectory = "currentSession"
        #expect(general.startDirectory(current: #"C:\dev"#, home: home, exists: all) == #"C:\dev"#)
        #expect(general.startDirectory(current: nil, home: home, exists: all) == home)
        general.newSessionDirectory = "custom"
        general.newSessionCustomDirectory = #"D:\work"#
        #expect(general.startDirectory(current: nil, home: home, exists: all) == #"D:\work"#)
        #expect(general.startDirectory(current: nil, home: home, exists: { _ in false }) == home)
    }

    @Test func theLanguageChoiceRoundTripsAndItsAbsenceFollowsWindows() throws {
        var general = GeneralSettings()
        #expect(general.language == nil)
        general.language = "uk"
        let decoded = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(general))
        #expect(decoded.language == "uk")
        #expect(try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"language":7}"#.utf8)).language == nil)
    }

    @Test func aNewSessionGoesLastOrAfterTheSelectedOne() {
        var general = GeneralSettings()
        #expect(general.insertionIndex(count: 3, selected: 0) == 3)
        general.newSessionPlacement = "afterCurrent"
        #expect(general.insertionIndex(count: 3, selected: 0) == 1)
        #expect(general.insertionIndex(count: 3, selected: nil) == 3)
        #expect(general.insertionIndex(count: 3, selected: 7) == 3)
    }

    @Test func anOlderFileGetsTheDefaultsAndABadScrollIsRefused() throws {
        let decoded = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"scrollLines": 40, "newSessionDirectory": "sideways"}"#.utf8))
        #expect(decoded.scrollLines == GeneralSettings.defaultScrollLines && decoded.directory == .home && !decoded.rightClickPastes)
        #expect(decoded.restoreMode == .none && decoded.undoClose && decoded.clipboardWrite == .allow)
        #expect(decoded.confirmQuit == nil && decoded.asksBeforeQuit)
        let unknown = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"clipboardWrite": "sometimes"}"#.utf8))
        #expect(unknown.clipboardWrite == .allow && unknown.effectiveLinkOpenMode == .browser)
        let newer = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"linkOpenMode": "overlay33"}"#.utf8))
        #expect(newer.effectiveLinkOpenMode == .browser && newer.linkOpenMode == "overlay33")
        var saved = GeneralSettings()
        saved.restoreMode = .live
        saved.confirmCloseSession = true
        saved.undoClose = false
        saved.scrollLines = 5
        saved.clipboardWrite = .ask
        saved.linkOpenMode = LinkOpenMode.overlay50.rawValue
        saved.confirmQuit = false
        let read = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(saved))
        #expect(read == saved && !read.asksBeforeQuit)
    }

    @Test func aWorkspaceRowClickFoldsByDefaultAsOnAMac() throws {
        #expect(GeneralSettings().rowClickExpands)
        var general = GeneralSettings()
        general.workspaceRowClickExpands = false
        let json = String(decoding: try JSONEncoder().encode(general), as: UTF8.self)
        #expect(json.contains(#""workspaceRowClickExpands":false"#))
        #expect(try !JSONDecoder().decode(GeneralSettings.self, from: Data(json.utf8)).rowClickExpands)
        #expect(try JSONDecoder().decode(GeneralSettings.self, from: Data("{}".utf8)).workspaceRowClickExpands == nil)
    }
}
