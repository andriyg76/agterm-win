import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct LogLevelTests {
    private func level(_ arguments: [String] = [], environment: String? = nil, settings: String? = nil) -> LogLevel {
        LogLevel.starting(arguments: ["agterm.exe"] + arguments, environment: environment.map { [LogLevel.environmentKey: $0] } ?? [:],
                          settings: settings.map { Data($0.utf8) })
    }

    @Test func keepsOnlyProblemsByDefault() {
        #expect(level() == .warn)
        #expect(LogLevel.error <= .warn)
        #expect(LogLevel.error > .off)
        #expect(LogLevel.debug > .warn)
        #expect(LogLevel.trace > .debug)
        #expect(LogLevel.outcome(true) == .debug)
        #expect(LogLevel.outcome(false) == .warn)
    }

    @Test func theArgumentWinsThenTheEnvironmentThenTheSettings() {
        let settings = #"{"general": {"logLevel": "error"}}"#
        #expect(level(settings: settings) == .error)
        #expect(level(environment: "debug", settings: settings) == .debug)
        #expect(level(["--log-level", "trace"], environment: "debug", settings: settings) == .trace)
    }

    @Test func passesOverWhatNamesNoLevel() {
        #expect(level(["--log-level", "loud"], environment: " DEBUG ") == .debug)
        #expect(level(["--log-level"]) == .warn)
        #expect(level(settings: "{broken") == .warn)
        #expect(level(["--", "tool", "--log-level", "trace"]) == .warn)
    }

    @Test func aSettingsSaveKeepsIt() throws {
        let read = try JSONDecoder().decode(GeneralSettings.self, from: Data(#"{"logLevel": "debug"}"#.utf8))
        let again = try JSONDecoder().decode(GeneralSettings.self, from: JSONEncoder().encode(read))
        #expect(again.logLevel == "debug")
    }

    @Test func thePaletteCommandNamesTheLevelInEffect() {
        let rows = Palette.commandRows(NativeMenu.logLevel(.warn))
        #expect(rows.map(\.title) == ["Log Level…"])
        #expect(rows.first?.subtitle == "agterm-win.log, now warn: warnings and errors")
    }

    @Test func theDialogStartsOnTheLevelInEffectAndCancelPicksNone() {
        let dialog = LogLevel.dialog(.debug)
        #expect(dialog.choices?.choices.map(\.id) == ["off", "error", "warn", "debug", "trace"])
        #expect(dialog.choices?.checked == ["debug"])
        #expect(LogLevel.picked(dialog.classicAnswer(picked: 0, choice: 4)) == .trace)
        #expect(LogLevel.picked(dialog.classicAnswer(picked: 1, choice: 4)) == nil)
    }
}
