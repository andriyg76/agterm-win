import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ General: new sessions, closing, restore, the mouse and clipboard, links, a workspace row's click, and the
/// remotes whose agterm-server starts at launch.
extension SettingsWindow {
    // the check box for `distributions[index]` has this id plus the index
    static let distributionBase: Int32 = 300
    // two a row, as many as the page holds; the menu starts any of them
    static let serverBoxes = 8

    // computed, so a language picked later shows in the next window
    static var directories: [(AppSettings.NewSessionDirectory, String)] {
        [(.home, L10n.t("value.directory.home")), (.currentSession, L10n.t("value.directory.currentSession")),
         (.custom, L10n.t("value.directory.custom"))]
    }
    static var placements: [(AppSettings.NewSessionPlacement, String)] {
        [(.end, L10n.t("value.placement.end")), (.afterCurrent, L10n.t("value.placement.afterCurrent"))]
    }
    static var flaggedLayouts: [(FlaggedViewLayout, String)] {
        [(.flat, L10n.t("value.flaggedLayout.flat")), (.plain, L10n.t("value.flaggedLayout.plain")),
         (.tree, L10n.t("value.flaggedLayout.tree"))]
    }
    static var clipboardWrites: [(ClipboardWriteMode, String)] {
        [(.allow, L10n.t("value.clipboardWrite.allow")), (.ask, L10n.t("value.clipboardWrite.ask")), (.deny, L10n.t("value.clipboardWrite.deny"))]
    }
    static var linkOpenModes: [(LinkOpenMode, String)] {
        [(.browser, L10n.t("value.linkOpen.browser")), (.overlay, L10n.t("value.linkOpen.overlay")),
         (.overlay95, L10n.t("value.linkOpen.overlayAt", ["percent": "95"])), (.overlay75, L10n.t("value.linkOpen.overlayAt", ["percent": "75"])),
         (.overlay50, L10n.t("value.linkOpen.overlayAt", ["percent": "50"]))]
    }
    static var serverUpdatePolicies: [(ServerUpdatePolicy, String)] {
        [(.ask, L10n.t("value.serverUpdate.ask")), (.replace, L10n.t("value.serverUpdate.replace")), (.older, L10n.t("value.serverUpdate.older"))]
    }
    /// restoreTitle is RestoreMode.displayName (agtermCore's, English) as this window shows it
    static func restoreTitle(_ mode: RestoreMode) -> String { L10n.t("value.restore.\(mode.rawValue)") }
    // Re-run commands joins once agterm-win reads a pane's foreground command
    static let restoreModes: [RestoreMode] = [.none, .rerun, .live]

    func addGeneral() {
        let general = original.general
        add("STATIC", L10n.t("settings.general.directory"), 0, 28, 48, 300, 18)
        let directory = add("COMBOBOX", "", Self.dropList, 28, 68, 300, 200, id: Control.directory.rawValue)
        fill(directory, Self.directories.map(\.1), selected: Self.directories.firstIndex { $0.0 == general.directory })
        let custom = add("EDIT", general.newSessionCustomDirectory ?? "", Int32(ES_AUTOHSCROLL) | Self.tabStop, 28, 100, 368, 24,
                         id: Control.customDirectory.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        let choose = add("BUTTON", L10n.t("settings.general.choose"), Self.push, 404, 99, 88, 26, id: Control.chooseDirectory.rawValue)
        EnableWindow(custom, general.directory == .custom ? true : false)
        EnableWindow(choose, general.directory == .custom ? true : false)
        add("STATIC", L10n.t("settings.general.placement"), 0, 28, 136, 300, 18)
        let placement = add("COMBOBOX", "", Self.dropList, 28, 156, 300, 200, id: Control.placement.rawValue)
        fill(placement, Self.placements.map(\.1), selected: Self.placements.firstIndex { $0.0 == general.placement })
        add("STATIC", L10n.t("settings.general.flaggedLayout"), 0, 340, 136, 152, 18)
        let flaggedLayout = add("COMBOBOX", "", Self.dropList, 340, 156, 152, 200, id: Control.flaggedLayout.rawValue)
        fill(flaggedLayout, Self.flaggedLayouts.map(\.1), selected: Self.flaggedLayouts.firstIndex { $0.0 == general.flaggedLayout })
        // here as on macOS, which moved it from a full Interface tab
        add("STATIC", L10n.t("settings.general.quickSize"), 0, 28, 196, 264, 18)
        let quickSize = add("COMBOBOX", "", Self.dropList, 300, 192, 192, 200, id: Control.quickSize.rawValue)
        fill(quickSize, [L10n.t("value.default")] + QuickTerminalMetrics.sizePercentChoices.map { L10n.t("value.quickSize.percent", ["percent": "\($0)"]) },
             selected: original.interface.quickSizePercent.flatMap { QuickTerminalMetrics.sizePercentChoices.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", L10n.t("settings.general.restore"), 0, 28, 226, 300, 18)
        let restore = add("COMBOBOX", "", Self.dropList, 28, 246, 220, 200, id: Control.restoreMode.rawValue)
        fill(restore, Self.restoreModes.map(Self.restoreTitle), selected: Self.restoreModes.firstIndex(of: general.restoreMode))
        if original.unreadableSettings != nil { SendMessageW(restore, UINT(CB_SETCURSEL), WPARAM(bitPattern: -1), 0) }
        let restoreHint = original.unreadableSettings.map { L10n.t("settings.general.unreadable", ["file": $0]) }
            ?? [L10n.t("settings.restartHint"), original.liveUnavailable].compactMap { $0 }.joined(separator: " ")
        add("STATIC", restoreHint, 0, 260, 242, 232, 36)
        // the toggles sit a row apart with no gap, so the row-click one fits above the mouse wheel's row
        check(add("BUTTON", L10n.t("settings.general.confirmClose"), Self.toggle, 28, 280, 232, 22, id: Control.confirmClose.rawValue),
              general.confirmCloseSession)
        check(add("BUTTON", L10n.t("settings.general.confirmQuit"), Self.toggle, 272, 280, 220, 22, id: Control.confirmQuit.rawValue), general.asksBeforeQuit)
        check(add("BUTTON", L10n.t("settings.general.undoClose"), Self.toggle, 28, 302, 464, 22, id: Control.undoClose.rawValue),
              general.undoClose)
        check(add("BUTTON", L10n.t("settings.general.rightClickPastes"), Self.toggle, 28, 324, 464, 22,
                  id: Control.rightClickPastes.rawValue), general.rightClickPastes)
        check(add("BUTTON", L10n.t("settings.general.inheritGhostty"), Self.toggle, 28, 346, 464, 22,
                  id: Control.inheritGhostty.rawValue), general.inheritsGlobalGhosttyConfig)
        check(add("BUTTON", L10n.t("settings.general.workspaceRowClick"), Self.toggle, 28, 368, 464, 22,
                  id: Control.workspaceRowClick.rawValue), general.rowClickExpands)
        add("STATIC", L10n.t("settings.general.scrollLines"), 0, 28, 390, 264, 18)
        addSpin(.scrollLines, .scrollArrows, 28, 410, width: 60,
                range: GeneralSettings.scrollLineRange.lowerBound...GeneralSettings.scrollLineRange.upperBound, value: general.scrollLines)
        add("STATIC", L10n.t("settings.general.clipboard"), 0, 300, 390, 192, 18)
        let clipboardWrite = add("COMBOBOX", "", Self.dropList, 300, 410, 192, 200, id: Control.clipboardWrite.rawValue)
        fill(clipboardWrite, Self.clipboardWrites.map(\.1), selected: Self.clipboardWrites.firstIndex { $0.0 == general.clipboardWrite })
        add("STATIC", L10n.t("settings.general.links"), 0, 28, 440, 240, 18)
        let linkOpenMode = add("COMBOBOX", "", Self.dropList, 28, 460, 240, 200, id: Control.linkOpenMode.rawValue)
        fill(linkOpenMode, Self.linkOpenModes.map(\.1), selected: Self.linkOpenModes.firstIndex { $0.0 == general.effectiveLinkOpenMode })
        add("STATIC", L10n.t("settings.general.serverUpdates"), 0, 300, 440, 192, 18)
        let serverUpdates = add("COMBOBOX", "", Self.dropList, 300, 460, 192, 200, id: Control.serverUpdates.rawValue)
        fill(serverUpdates, Self.serverUpdatePolicies.map(\.1),
             selected: Self.serverUpdatePolicies.firstIndex { $0.0 == general.serverUpdatePolicy })
        addCaption(L10n.t("settings.general.serverAtLaunch"), 28, 492, 464)
        for (index, distribution) in distributions.prefix(Self.serverBoxes).enumerated() {
            let box = add("BUTTON", distribution, Self.toggle, 28 + Int32(index % 2) * 244, 514 + Int32(index / 2) * 23, 220, 22,
                          id: Self.distributionBase + Int32(index))
            check(box, original.serverAtLaunch.contains(distribution))
        }
        if distributions.isEmpty { add("STATIC", L10n.t("settings.general.noRemotes"), 0, 28, 514, 464, 18) }
    }

    var general: GeneralSettings {
        var general = original.general
        let directoryRow = row(.directory), placementRow = row(.placement)
        general.newSessionDirectory = Self.directories.indices.contains(directoryRow) ? Self.directories[directoryRow].0.rawValue : nil
        let custom = text(.customDirectory).trimmingCharacters(in: .whitespaces)
        general.newSessionCustomDirectory = custom.isEmpty ? nil : custom
        general.newSessionPlacement = Self.placements.indices.contains(placementRow) ? Self.placements[placementRow].0.rawValue : nil
        let layoutRow = row(.flaggedLayout)
        let layout = Self.flaggedLayouts.indices.contains(layoutRow) ? Self.flaggedLayouts[layoutRow].0 : .flat
        general.flaggedViewLayout = layout == .flat ? nil : layout.rawValue
        let restoreRow = row(.restoreMode)
        general.restoreMode = Self.restoreModes.indices.contains(restoreRow) ? Self.restoreModes[restoreRow] : original.general.restoreMode
        let clipboardRow = row(.clipboardWrite)
        general.clipboardWrite = Self.clipboardWrites.indices.contains(clipboardRow) ? Self.clipboardWrites[clipboardRow].0 : .allow
        let linkRow = row(.linkOpenMode)
        let link = Self.linkOpenModes.indices.contains(linkRow) ? Self.linkOpenModes[linkRow].0 : .browser
        general.linkOpenMode = link == .browser ? nil : link.rawValue
        let serverRow = row(.serverUpdates)
        let policy = Self.serverUpdatePolicies.indices.contains(serverRow) ? Self.serverUpdatePolicies[serverRow].0 : .ask
        general.serverUpdates = policy == .ask ? nil : policy
        general.confirmCloseSession = checked(.confirmClose)
        general.confirmQuit = checked(.confirmQuit) ? nil : false
        general.undoClose = checked(.undoClose)
        general.rightClickPastes = checked(.rightClickPastes)
        general.inheritGlobalGhosttyConfig = checked(.inheritGhostty) ? true : nil
        general.workspaceRowClickExpands = checked(.workspaceRowClick) ? nil : false
        general.scrollLines = min(max(spinValue(.scrollArrows), GeneralSettings.scrollLineRange.lowerBound), GeneralSettings.scrollLineRange.upperBound)
        general.language = language
        // Settings ▸ SSH's choices are kept with General's (#909)
        systemGeneral(&general)
        return general
    }

    var serverAtLaunch: Set<String> {
        Set(distributions.prefix(Self.serverBoxes).enumerated().filter { index, _ in
            checked(GetDlgItem(window, Self.distributionBase + Int32(index)))
        }.map(\.element))
    }

    /// generalCommand answers General's controls; false for another section's.
    func generalCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.directory.rawValue where notification == CBN_SELCHANGE:
            let custom = Self.directories.indices.contains(row(.directory)) && Self.directories[row(.directory)].0 == .custom
            EnableWindow(item(.customDirectory), custom ? true : false)
            EnableWindow(item(.chooseDirectory), custom ? true : false)
        case Control.chooseDirectory.rawValue where notification == BN_CLICKED:
            if let path = pickFolder(L10n.t("settings.general.chooseTitle"), start: text(.customDirectory)) {
                SetWindowTextW(item(.customDirectory), Array(path.utf16) + [0])
            }
        default: return false
        }
        return true
    }
}
