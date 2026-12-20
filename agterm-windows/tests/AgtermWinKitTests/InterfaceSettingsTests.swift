import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct InterfaceSettingsTests {
    @Test func theDefaultsAreMacOSs() {
        let settings = InterfaceSettings()
        #expect(settings.hidden.contains(.overlayToggle) && !settings.hidden.contains(.scratch))
        #expect(settings.infoDisplay == .always && settings.quickSizePercent == nil)
    }

    @Test func densityIsStoredAsMacOSStoresIt() throws {
        var settings = InterfaceSettings()
        #expect(settings.density == .standard && settings.sidebarDensity == nil)
        settings.density = .compact
        #expect(settings.sidebarDensity == "compact")
        let decoded = try JSONDecoder().decode(InterfaceSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.density == .compact)
        settings.density = .standard
        #expect(settings.sidebarDensity == nil)
    }

    @Test func aToggleWritesTheListItsDefaultLeavesItOutOf() throws {
        var settings = InterfaceSettings()
        settings.setVisible(.scratch, false)
        settings.setVisible(.overlayToggle, true)
        #expect(settings.hiddenInterfaceElements == ["scratch"] && settings.shownInterfaceElements == ["overlayToggle"])
        #expect(settings.hidden.contains(.scratch) && !settings.hidden.contains(.overlayToggle))
        settings.setVisible(.scratch, true)
        settings.setVisible(.overlayToggle, false)
        #expect(settings == InterfaceSettings())
        let decoded = try JSONDecoder().decode(NativeSettings.self, from: Data(#"{"interface": {"hiddenInterfaceElements": ["newSession", "later"]}}"#.utf8))
        #expect(decoded.interface.hidden.contains(.newSession))
    }

    @Test func theIconFallsBackToTheInstallersChoiceAndStoresOnlyADifferentOne() throws {
        var settings = InterfaceSettings()
        #expect(settings.icon(installed: nil) == .indigo && settings.icon(installed: .emerald) == .emerald)
        settings.setIcon(.blue, installed: .emerald)
        let decoded = try JSONDecoder().decode(InterfaceSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.appIcon == "blue" && decoded.icon(installed: .emerald) == .blue)
        settings.setIcon(.emerald, installed: .emerald)
        #expect(settings.appIcon == nil)
        settings.appIcon = "violet"
        #expect(settings.icon(installed: nil) == .indigo)
    }

    @Test func theInstallersIconFileNamesAColorAndTheGroupsFollowCaseOrder() {
        #expect(AppIconColor.installed("Emerald\r\n") == .emerald)
        #expect(AppIconColor.installed(nil) == nil && AppIconColor.installed("") == nil && AppIconColor.installed("violet") == nil)
        #expect(AppIconColor.installed("terracotta") == .terracotta && AppIconColor.installed("Ocean") == .ocean)
        #expect(AppIconColor.allCases.map(\.group) == Array(1...9) && AppIconColor.indigo.group == 1 && AppIconColor.lime.group == 9)
    }

    @Test func onlyTheElementsWindowsDrawsGetAToggle() {
        #expect(InterfaceSettings.elements(in: .titleBar)
            == [.workspaceName, .sessionName, .windowName, .sessionContext, .sidebarToggle, .backForward, .remoteHost, .recentSessions, .snoozed, .scratch, .split, .overlayToggle, .dashboard, .quickTerminal, .customCommands, .updates, .settingsButton])
        #expect(InterfaceSettings.elements(in: .sidebar) == [.newWorkspace, .newSession, .flaggedView, .focusFilter, .workspaceAddSession, .workspaceIcons, .sessionIcons,
                                                                  .workspaceChevrons, .sessionProgress])
    }

    @Test func anUpdateWaitingPutsItsButtonLastUnlessItsElementIsHidden() {
        let bar = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, update: true)
        #expect(bar.trailing.last == .update && bar.span(of: .update).right == bar.span(of: .minimize).left)
        #expect(bar.hit(x: bar.span(of: .update).left + 1, y: 20, topBorder: 6) == .button(.update))
        #expect(TitleBar.Button.update.command == .checkForUpdates && TitleBar.Button.update.tip() == "Update Available")
        #expect(!TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [.updates], update: true).shows(.update))
    }

    @Test func theInfoLineFollowsTheDisplayChoice() {
        var settings = InterfaceSettings()
        #expect(settings.showsInfo(flaggedView: false))
        settings.sessionInfoDisplay = SessionInfoDisplay.flagged.rawValue
        #expect(!settings.showsInfo(flaggedView: false) && settings.showsInfo(flaggedView: true))
        settings.sessionInfoDisplay = SessionInfoDisplay.off.rawValue
        #expect(!settings.showsInfo(flaggedView: true))
        settings.quickTerminalSizePercent = 37
        #expect(settings.quickSizePercent == nil)
    }

    @Test func hiddenButtonsCloseUpAndTheCaptionDropsItsParts() {
        let full = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96)
        let bar = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [.scratch, .sidebarToggle, .dashboard, .quickTerminal, .backForward])
        #expect(bar.trailing == [.recent, .snoozed, .split, .overlays, .zoom, .customCommands, .settings] && !bar.shows(.scratch) && !bar.shows(.sidebar) && bar.shows(.close))
        #expect(bar.span(of: .settings).right == bar.span(of: .minimize).left && bar.title.right > full.title.right)
        #expect(bar.span(of: .sidebar).isEmpty && bar.menuSpans.first!.span.left == full.menuSpans.first!.span.left)
        #expect(bar.hit(x: full.span(of: .sidebar).left + 1, y: 20, topBorder: 6) != .button(.sidebar))
        let none = TitleBar(width: 1300, sidebarWidth: 240, dpi: 96, elements: [.scratch, .split, .overlayToggle, .dashboard, .quickTerminal, .customCommands, .settingsButton])
        #expect(none.trailing == [.recent, .snoozed, .zoom] && !none.title.isEmpty)
        #expect(TitleBar.caption(name: "build", context: "PR 12", hidden: [.sessionName]) == "PR 12")
        #expect(!full.shows(.update))
        #expect(TitleBar.caption(name: "build", context: "PR 12", hidden: [.sessionContext]) == "build")
    }

    @Test func activeWindowOnlyIsStoredAsMacOSStoresIt() throws {
        var settings = InterfaceSettings()
        #expect(!settings.activeWindowOnly && settings.autoHideSidebarInactiveWindows == nil)
        settings.activeWindowOnly = true
        let json = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        #expect(json.contains(#""autoHideSidebarInactiveWindows":true"#))
        settings.activeWindowOnly = false
        #expect(settings.autoHideSidebarInactiveWindows == nil)
    }
}
