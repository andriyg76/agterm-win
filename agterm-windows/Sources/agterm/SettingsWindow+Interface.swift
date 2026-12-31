import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Interface: which title-bar and sidebar elements show, whether only the frontmost window shows its sidebar,
/// the session info, the dialog style and the app icon.
extension SettingsWindow {
    // the check box for an Interface element has this id plus the element's index in `InterfaceElement.allCases`
    static let elementBase: Int32 = 400

    static func elementId(_ element: InterfaceElement) -> Int32 {
        elementBase + Int32(InterfaceElement.allCases.firstIndex(of: element) ?? 0)
    }

    func addInterface() {
        func elementBoxes(_ title: String, _ section: InterfaceElement.Section, top: Int32) -> Int32 {
            addCaption(title, 28, top, 464)
            let elements = InterfaceSettings.elements(in: section)
            for (index, element) in elements.enumerated() {
                // rows 22 apart keep both sections and the rows under them above the Save button
                let box = add("BUTTON", Self.elementTitle(element), Self.toggle, 28 + Int32(index % 2) * 244, top + 24 + Int32(index / 2) * 22, 220, 22,
                              id: Self.elementId(element))
                check(box, !original.interface.hidden.contains(element))
            }
            return top + 24 + Int32((elements.count + 1) / 2) * 22
        }
        let sidebarTop = elementBoxes(L10n.t("settings.interface.titleBar"), .titleBar, top: 48) + 16
        // Active window only takes the next cell after the sidebar's elements, as on macOS
        let sidebarCount = InterfaceSettings.elements(in: .sidebar).count
        _ = elementBoxes(L10n.t("settings.interface.sidebar"), .sidebar, top: sidebarTop)
        let activeOnly = add("BUTTON", L10n.t("settings.interface.activeWindowOnly"), Self.toggle, 28 + Int32(sidebarCount % 2) * 244, sidebarTop + 24 + Int32(sidebarCount / 2) * 24,
                             220, 22, id: Control.activeWindowOnly.rawValue)
        check(activeOnly, original.interface.activeWindowOnly)
        let infoTop = sidebarTop + 24 + Int32(sidebarCount / 2 + 1) * 24 + 8
        add("STATIC", L10n.t("settings.interface.sessionInfo"), 0, 28, infoTop + 4, 120, 18)
        let sessionInfo = add("COMBOBOX", "", Self.dropList, 152, infoTop, 220, 200, id: Control.sessionInfo.rawValue)
        fill(sessionInfo, SessionInfoDisplay.allCases.map { L10n.t("value.sessionInfo.\($0.rawValue)") },
             selected: SessionInfoDisplay.allCases.firstIndex(of: original.interface.infoDisplay))
        addCaption(L10n.t("settings.interface.dialogs"), 28, infoTop + 46, 464)
        add("STATIC", L10n.t("settings.interface.dialogStyle"), 0, 28, infoTop + 74, 120, 18)
        let dialogStyle = add("COMBOBOX", "", Self.dropList, 152, infoTop + 70, 220, 200, id: Control.dialogStyle.rawValue)
        fill(dialogStyle, DialogStyle.allCases.map(Self.dialogStyleName), selected: DialogStyle.allCases.firstIndex(of: original.interface.dialog))
        addCaption(L10n.t("settings.interface.appIcon"), 28, infoTop + 112, 464)
        add("STATIC", L10n.t("settings.interface.appIconColor"), 0, 28, infoTop + 140, 120, 18)
        let appIcon = add("COMBOBOX", "", Self.dropList, 152, infoTop + 136, 220, 260, id: Control.appIcon.rawValue)
        fill(appIcon, AppIconColor.allCases.map(\.displayName),
             selected: AppIconColor.allCases.firstIndex(of: original.interface.icon(installed: NativeApp.installedIcon)))
    }

    /// elementTitle is agtermCore's English InterfaceElement.displayName as this window shows it.
    static func elementTitle(_ element: InterfaceElement) -> String { L10n.t("value.element.\(element.rawValue)") }

    /// dialogStyleName is how Settings names a dialog style: the classic card, or drawn over the window like a terminal ask.
    static func dialogStyleName(_ style: DialogStyle) -> String {
        L10n.t("value.dialogStyle.\(style.rawValue)")
    }

    /// interface reads Interface's elements, session info, quick terminal size, dialog style and app icon, and Appearance's
    /// sidebar density and toolbar.
    var interface: InterfaceSettings {
        var interface = original.interface
        for element in InterfaceSettings.elements(in: .titleBar) + InterfaceSettings.elements(in: .sidebar) {
            interface.setVisible(element, checked(GetDlgItem(window, Self.elementId(element))))
        }
        let infoRow = row(.sessionInfo)
        let info = SessionInfoDisplay.allCases.indices.contains(infoRow) ? SessionInfoDisplay.allCases[infoRow] : .always
        interface.sessionInfoDisplay = info == .always ? nil : info.rawValue
        let quickRow = row(.quickSize)
        interface.quickTerminalSizePercent = QuickTerminalMetrics.sizePercentChoices.indices.contains(quickRow - 1)
            ? QuickTerminalMetrics.sizePercentChoices[quickRow - 1] : nil
        let densityRow = row(.sidebarDensity)
        interface.density = SidebarDensity.allCases.indices.contains(densityRow) ? SidebarDensity.allCases[densityRow] : .standard
        let toolbarRow = row(.toolbarMode)
        if Self.toolbarModes.indices.contains(toolbarRow) { interface.toolbar = Self.toolbarModes[toolbarRow].mode }
        let dialogRow = row(.dialogStyle)
        interface.dialog = DialogStyle.allCases.indices.contains(dialogRow) ? DialogStyle.allCases[dialogRow] : .classic
        interface.activeWindowOnly = checked(.activeWindowOnly)
        let iconRow = row(.appIcon)
        if AppIconColor.allCases.indices.contains(iconRow) { interface.setIcon(AppIconColor.allCases[iconRow], installed: NativeApp.installedIcon) }
        return interface
    }
}
