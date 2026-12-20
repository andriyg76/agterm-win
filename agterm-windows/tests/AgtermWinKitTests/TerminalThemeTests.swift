import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct TerminalThemeTests {
    @Test func aGhosttyThemeFileParses() {
        let theme = TerminalTheme(parsing: """
            palette = 0=#21222c
            palette = 15 = #ffffff
            background = #282a36
            foreground = f8f8f2
            cursor-color = #f8f8f2
            cursor-text = #282a36
            selection-background = #44475a
            # comment
            font-size = 14
            palette = 300=#000000
            """)
        #expect(theme.background == 0x282A36 && theme.foreground == 0xF8F8F2 && theme.cursor == 0xF8F8F2 && theme.cursorText == 0x282A36)
        #expect(theme.selectionBackground == 0x44475A && theme.palette == [0: 0x21222C, 15: 0xFFFFFF])
    }

    @Test func theUsersFolderComesFirstAndTheLicenseIsNoTheme() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("themes-\(UUID().uuidString)")
        let user = root.appendingPathComponent("user"), bundled = root.appendingPathComponent("bundled")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [user, bundled] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try "background = #000001".write(to: user.appendingPathComponent("Nord"), atomically: true, encoding: .utf8)
        try "background = #000002".write(to: bundled.appendingPathComponent("Nord"), atomically: true, encoding: .utf8)
        try "background = #000003".write(to: bundled.appendingPathComponent("Dracula"), atomically: true, encoding: .utf8)
        try "MIT".write(to: bundled.appendingPathComponent("LICENSE"), atomically: true, encoding: .utf8)
        let themes = TerminalThemes(userDirectory: user, bundledDirectory: bundled)
        #expect(themes.catalog.names == ["Dracula", "Nord"])
        #expect(themes.theme(named: "Nord")?.background == 1 && themes.theme(named: "Dracula")?.background == 3)
        #expect(themes.theme(named: "../Nord") == nil && themes.theme(named: "Missing") == nil)
    }

    @Test func theDarkThemeShowsOnlyInDarkModeWhileFollowing() {
        let appearance = Appearance(theme: "Nord", darkTheme: "Dracula", followsSystem: true)
        #expect(appearance.activeTheme(dark: true) == "Dracula" && appearance.activeTheme(dark: false) == "Nord")
        #expect(Appearance(theme: "Nord", darkTheme: "Dracula").activeTheme(dark: true) == "Nord")
    }

    @Test func alwaysDarkReplacesOnlyALightTheme() throws {
        let appearance = Appearance(theme: "Solarized Light", alwaysDark: true)
        #expect(appearance.keepsTerminalDark(selectedIsDark: false) && !appearance.keepsTerminalDark(selectedIsDark: true))
        #expect(!Appearance(theme: "Solarized Light").keepsTerminalDark(selectedIsDark: false))
        let saved = try JSONDecoder().decode(Appearance.self, from: JSONEncoder().encode(appearance))
        let older = try JSONDecoder().decode(Appearance.self, from: Data("{}".utf8))
        #expect(saved.alwaysDark && !older.alwaysDark)
    }

    @Test func themeSetFollowsTheMacRules() throws {
        let catalog = ThemeCatalog(names: ["Dracula", "Nord"])
        let start = Appearance(theme: "Nord")
        #expect(start.setting(name: "Nord", light: "Dracula", dark: nil, catalog: catalog) == .failure(.both))
        #expect(start.setting(name: nil, light: nil, dark: "Gone", catalog: catalog) == .failure(.unknown("Gone")))
        #expect(try start.setting(name: nil, light: nil, dark: nil, catalog: catalog).get().theme == nil)
        let following = try! start.setting(name: nil, light: nil, dark: "Dracula", catalog: catalog).get()
        #expect(following.followsSystem && following.theme == "Nord" && following.darkTheme == "Dracula")
        let stopped = try! following.setting(name: nil, light: nil, dark: "none", catalog: catalog).get()
        #expect(!stopped.followsSystem && stopped.darkTheme == nil && stopped.theme == "Nord")
    }

    @Test func savedAppearanceSurvivesAndAnOlderFileHasNone() throws {
        var settings = NativeSettings()
        settings.appearance = Appearance(theme: "Nord", darkTheme: "Dracula", followsSystem: true, fontFamily: "Consolas")
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(NativeSettings.self, from: data).appearance == settings.appearance)
        #expect(try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"appearance": {"theme": "Nord"}}"#.utf8)).appearance == Appearance(theme: "Nord"))
        #expect(try JSONDecoder().decode(NativeSettings.self, from: Data("{}".utf8)).appearance == Appearance())
    }

    @Test func fontSizesDefaultTo13AndClampToTheMacRange() throws {
        #expect(Appearance().effectiveSidebarFontSize == 13 && Appearance().effectiveInterfaceFontSize == 13)
        let set = Appearance(sidebarFontSize: 30, interfaceFontSize: 4)
        #expect(set.effectiveSidebarFontSize == 20 && set.effectiveInterfaceFontSize == 9)
        let kept = Appearance(theme: "Nord", sidebarFontSize: 15, interfaceFontSize: 11)
        #expect(try JSONDecoder().decode(Appearance.self, from: JSONEncoder().encode(kept)) == kept)
        #expect(Appearance.stored(fontSize: 13, default: AppSettings.defaultSidebarFontSize) == nil)
        #expect(Appearance.stored(fontSize: 16, default: AppSettings.defaultSidebarFontSize) == 16)
    }

    @Test func theCursorIsStoredUnderTheMacKeysAndLayeredOverGhosttyConf() throws {
        let picked = Appearance(cursorStyle: "bar", cursorBlink: false)
        let json = String(decoding: try JSONEncoder().encode(picked), as: UTF8.self)
        #expect(json.contains(#""cursorStyle":"bar""#) && json.contains(#""cursorBlink":false"#))
        #expect(try JSONDecoder().decode(Appearance.self, from: Data(json.utf8)) == picked)
        #expect(try JSONDecoder().decode(Appearance.self, from: Data("{}".utf8)).cursorStyle == nil)

        let conf = GhosttyConfig(pairs: [("cursor-style", "underline"), ("cursor-style-blink", "true")])
        #expect(Appearance().cursor(config: GhosttyConfig()) == TerminalCursorConfig(shape: .block, blink: nil))
        #expect(Appearance().cursor(config: conf) == TerminalCursorConfig(shape: .underline, blink: true))
        #expect(picked.cursor(config: conf) == TerminalCursorConfig(shape: .bar, blink: false))
        // a shape Settings does not offer shows as Default and leaves ghostty.conf in charge
        let handWritten = Appearance(cursorStyle: "block_hollow")
        #expect(handWritten.effectiveCursorStyle == nil && handWritten.cursor(config: conf).shape == .underline)
    }

    @Test func aPhoneTakesTheResolvedCursor() {
        let look = TerminalTheme.phoneLook(nil)
        #expect(look.cursorStyle == "block" && look.cursorBlink == nil)
        let bar = TerminalTheme.phoneLook(nil, cursor: TerminalCursorConfig(shape: .bar, blink: false))
        #expect(bar.cursorStyle == "bar" && bar.cursorBlink == false)
    }

    @Test func theMuteIsStoredUnderTheMacKeyAndDefaultsTo5() throws {
        #expect(Appearance().effectiveInactivePaneMuteStrength == 5)
        #expect(Appearance(inactivePaneMuteStrength: 0).effectiveInactivePaneMuteStrength == 0)
        #expect(Appearance(inactivePaneMuteStrength: 14).effectiveInactivePaneMuteStrength == 10)
        let muted = Appearance(inactivePaneMuteStrength: 8)
        let json = String(decoding: try JSONEncoder().encode(muted), as: UTF8.self)
        #expect(json.contains(#""inactivePaneMuteStrength":8"#))
        #expect(try JSONDecoder().decode(Appearance.self, from: Data(json.utf8)) == muted)
        #expect(try JSONDecoder().decode(Appearance.self, from: Data("{}".utf8)).inactivePaneMuteStrength == nil)
    }

    @Test func sidebarTintAndWorkspaceWeightKeepTheMacKeys() throws {
        #expect(Appearance().effectiveSidebarBackgroundShift == 5 && Appearance().effectiveSidebarWorkspaceWeight == .medium)
        #expect(Appearance(sidebarBackgroundShift: 12).effectiveSidebarBackgroundShift == 10)
        #expect(Appearance(sidebarWorkspaceWeight: "heavy").effectiveSidebarWorkspaceWeight == .medium)
        let picked = Appearance(sidebarBackgroundShift: 8, sidebarWorkspaceWeight: "bold")
        let json = String(decoding: try JSONEncoder().encode(picked), as: UTF8.self)
        #expect(json.contains(#""sidebarBackgroundShift":8"#) && json.contains(#""sidebarWorkspaceWeight":"bold""#))
        #expect(try JSONDecoder().decode(Appearance.self, from: Data(json.utf8)) == picked)
        #expect(picked.effectiveSidebarWorkspaceWeight == .bold)
    }

    @Test func sidebarTintStepsAreNamedAsAMacsSliderNamesThem() {
        #expect(Appearance.sidebarShiftLabel(5) == "None")
        #expect(Appearance.sidebarShiftLabel(3) == "Lighter 2")
        #expect(Appearance.sidebarShiftLabel(10) == "Darker 5")
        #expect(Appearance.sidebarShiftLabel(0) == "Lighter 5")
    }

    @Test func workspaceWeightsDrawInDirectWritesWeights() {
        #expect(SidebarWorkspaceWeight.allCases.map(\.fontWeight) == [300, 400, 500, 600, 700])
    }
}
