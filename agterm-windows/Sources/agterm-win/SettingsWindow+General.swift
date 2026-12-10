import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ General: new sessions, closing, restore, the mouse and clipboard, links, and the remotes whose agterm-server
/// starts at launch.
extension SettingsWindow {
    // the check box for `distributions[index]` has this id plus the index
    static let distributionBase: Int32 = 300
    // two a row, as many as the page holds; the menu starts any of them
    static let serverBoxes = 8

    /// labeled pairs each choice with its `settings.general.<group>.<name>` text.
    private static func labeled<Choice>(_ group: String, _ choices: [(Choice, String)]) -> [(Choice, String)] {
        choices.map { ($0.0, L10n.t("settings.general.\(group).\($0.1)")) }
    }

    static let directories: [(AppSettings.NewSessionDirectory, String)] =
        labeled("directory", [(.home, "home"), (.currentSession, "currentSession"), (.custom, "custom")])
    static let placements: [(AppSettings.NewSessionPlacement, String)] = labeled("placement", [(.end, "end"), (.afterCurrent, "afterCurrent")])
    static let flaggedLayouts: [(FlaggedViewLayout, String)] = labeled("flaggedLayout", [(.flat, "flat"), (.plain, "plain"), (.tree, "tree")])
    static let clipboardWrites: [(ClipboardWriteMode, String)] = labeled("clipboard", [(.allow, "allow"), (.ask, "ask"), (.deny, "deny")])
    static let linkOpenModes: [(LinkOpenMode, String)] = labeled("links", [
        (.browser, "browser"), (.overlay, "overlay"), (.overlay95, "overlay95"), (.overlay75, "overlay75"), (.overlay50, "overlay50"),
    ])
    static let serverUpdatePolicies: [(ServerUpdatePolicy, String)] =
        labeled("serverUpdates", [(.ask, "ask"), (.replace, "replace"), (.older, "older")])
    // Re-run commands joins once agterm-win reads a pane's foreground command
    static let restoreModes: [RestoreMode] = [.none, .rerun, .live]

    func addGeneral() {
        let general = original.general
        add("STATIC", L10n.t("settings.general.directoryLabel"), 0, 28, 48, 300, 18)
        let directory = add("COMBOBOX", "", Self.dropList, 28, 68, 300, 200, id: Control.directory.rawValue)
        fill(directory, Self.directories.map(\.1), selected: Self.directories.firstIndex { $0.0 == general.directory })
        let custom = add("EDIT", general.newSessionCustomDirectory ?? "", Int32(ES_AUTOHSCROLL) | Self.tabStop, 28, 100, 368, 24,
                         id: Control.customDirectory.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        let choose = add("BUTTON", L10n.t("settings.general.choose"), Self.push, 404, 99, 88, 26, id: Control.chooseDirectory.rawValue)
        EnableWindow(custom, general.directory == .custom ? true : false)
        EnableWindow(choose, general.directory == .custom ? true : false)
        add("STATIC", L10n.t("settings.general.placementLabel"), 0, 28, 136, 300, 18)
        let placement = add("COMBOBOX", "", Self.dropList, 28, 156, 300, 200, id: Control.placement.rawValue)
        fill(placement, Self.placements.map(\.1), selected: Self.placements.firstIndex { $0.0 == general.placement })
        add("STATIC", L10n.t("settings.general.flaggedLayoutLabel"), 0, 340, 136, 152, 18)
        let flaggedLayout = add("COMBOBOX", "", Self.dropList, 340, 156, 152, 200, id: Control.flaggedLayout.rawValue)
        fill(flaggedLayout, Self.flaggedLayouts.map(\.1), selected: Self.flaggedLayouts.firstIndex { $0.0 == general.flaggedLayout })
        // here as on macOS, which moved it from a full Interface tab
        add("STATIC", L10n.t("settings.general.quickSizeLabel"), 0, 28, 196, 264, 18)
        let quickSize = add("COMBOBOX", "", Self.dropList, 300, 192, 192, 200, id: Control.quickSize.rawValue)
        let percents = QuickTerminalMetrics.sizePercentChoices.map { L10n.t("settings.general.quickSizePercent", ["percent": String($0)]) }
        fill(quickSize, [L10n.t("settings.general.quickSizeDefault")] + percents,
             selected: original.interface.quickSizePercent.flatMap { QuickTerminalMetrics.sizePercentChoices.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", L10n.t("settings.general.restoreLabel"), 0, 28, 226, 300, 18)
        let restore = add("COMBOBOX", "", Self.dropList, 28, 246, 220, 200, id: Control.restoreMode.rawValue)
        fill(restore, Self.restoreModes.map { L10n.t("value.restoreMode.\($0.rawValue)") }, selected: Self.restoreModes.firstIndex(of: general.restoreMode))
        let restoreHint = [L10n.t("settings.restartHint"), original.liveUnavailable].compactMap { $0 }.joined(separator: " ")
        add("STATIC", restoreHint, 0, 260, 242, 232, 40)
        check(add("BUTTON", L10n.t("settings.general.confirmClose"), Self.toggle, 28, 286, 232, 22, id: Control.confirmClose.rawValue),
              general.confirmCloseSession)
        check(add("BUTTON", L10n.t("settings.general.confirmQuit"), Self.toggle, 272, 286, 220, 22, id: Control.confirmQuit.rawValue), general.asksBeforeQuit)
        check(add("BUTTON", L10n.t("settings.general.undoClose"), Self.toggle, 28, 310, 464, 22, id: Control.undoClose.rawValue),
              general.undoClose)
        check(add("BUTTON", L10n.t("settings.general.rightClickPastes"), Self.toggle, 28, 334, 464, 22,
                  id: Control.rightClickPastes.rawValue), general.rightClickPastes)
        check(add("BUTTON", L10n.t("settings.general.inheritGhostty"), Self.toggle, 28, 358, 464, 22,
                  id: Control.inheritGhostty.rawValue), general.inheritsGlobalGhosttyConfig)
        add("STATIC", L10n.t("settings.general.scrollLines"), 0, 28, 390, 264, 18)
        addSpin(.scrollLines, .scrollArrows, 28, 410, width: 60,
                range: GeneralSettings.scrollLineRange.lowerBound...GeneralSettings.scrollLineRange.upperBound, value: general.scrollLines)
        add("STATIC", L10n.t("settings.general.clipboardLabel"), 0, 300, 390, 192, 18)
        let clipboardWrite = add("COMBOBOX", "", Self.dropList, 300, 410, 192, 200, id: Control.clipboardWrite.rawValue)
        fill(clipboardWrite, Self.clipboardWrites.map(\.1), selected: Self.clipboardWrites.firstIndex { $0.0 == general.clipboardWrite })
        add("STATIC", L10n.t("settings.general.linksLabel"), 0, 28, 440, 240, 18)
        let linkOpenMode = add("COMBOBOX", "", Self.dropList, 28, 460, 240, 200, id: Control.linkOpenMode.rawValue)
        fill(linkOpenMode, Self.linkOpenModes.map(\.1), selected: Self.linkOpenModes.firstIndex { $0.0 == general.effectiveLinkOpenMode })
        add("STATIC", L10n.t("settings.general.serverUpdatesLabel"), 0, 300, 440, 192, 18)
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
        general.restoreMode = Self.restoreModes.indices.contains(restoreRow) ? Self.restoreModes[restoreRow] : .none
        let clipboardRow = row(.clipboardWrite)
        general.clipboardWrite = Self.clipboardWrites.indices.contains(clipboardRow) ? Self.clipboardWrites[clipboardRow].0 : .allow
        let linkRow = row(.linkOpenMode)
        let link = Self.linkOpenModes.indices.contains(linkRow) ? Self.linkOpenModes[linkRow].0 : .browser
        general.linkOpenMode = link == .browser ? nil : link.rawValue
        let serverRow = row(.serverUpdates)
        let policy = Self.serverUpdatePolicies.indices.contains(serverRow) ? Self.serverUpdatePolicies[serverRow].0 : .ask
        general.serverUpdates = policy == .ask ? nil : policy
        general.language = language
        general.dialect = dialect
        general.confirmCloseSession = checked(.confirmClose)
        general.confirmQuit = checked(.confirmQuit) ? nil : false
        general.undoClose = checked(.undoClose)
        general.rightClickPastes = checked(.rightClickPastes)
        general.inheritGlobalGhosttyConfig = checked(.inheritGhostty) ? true : nil
        general.scrollLines = min(max(spinValue(.scrollArrows), GeneralSettings.scrollLineRange.lowerBound), GeneralSettings.scrollLineRange.upperBound)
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
