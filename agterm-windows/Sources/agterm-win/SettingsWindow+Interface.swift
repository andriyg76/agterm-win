import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Interface: which title-bar and sidebar elements show, the session info, the quick terminal's size, the
/// dialog style and the app icon.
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
                let box = add("BUTTON", L10n.t("value.interfaceElement.\(element.rawValue)"), Self.toggle, 28 + Int32(index % 2) * 244, top + 24 + Int32(index / 2) * 24, 220, 22,
                              id: Self.elementId(element))
                check(box, !original.interface.hidden.contains(element))
            }
            return top + 24 + Int32((elements.count + 1) / 2) * 24
        }
        let sidebarTop = elementBoxes(L10n.t("settings.interface.titleBar"), .titleBar, top: 48) + 16
        let infoTop = elementBoxes(L10n.t("settings.interface.sidebar"), .sidebar, top: sidebarTop) + 8
        add("STATIC", L10n.t("settings.interface.sessionInfo"), 0, 28, infoTop + 4, 120, 18)
        let sessionInfo = add("COMBOBOX", "", Self.dropList, 152, infoTop, 220, 200, id: Control.sessionInfo.rawValue)
        fill(sessionInfo, SessionInfoDisplay.allCases.map { L10n.t("value.sessionInfo.\($0.rawValue)") },
             selected: SessionInfoDisplay.allCases.firstIndex(of: original.interface.infoDisplay))
        addCaption(L10n.t("settings.interface.quickTerminal"), 28, infoTop + 46, 464)
        add("STATIC", L10n.t("settings.interface.quickSize"), 0, 28, infoTop + 74, 120, 18)
        let quickSize = add("COMBOBOX", "", Self.dropList, 152, infoTop + 70, 220, 200, id: Control.quickSize.rawValue)
        fill(quickSize, [L10n.t("settings.interface.quickSizeDefault")] + QuickTerminalMetrics.sizePercentChoices.map { L10n.t("settings.interface.quickSizePercent", ["percent": String($0)]) },
             selected: original.interface.quickSizePercent.flatMap { QuickTerminalMetrics.sizePercentChoices.firstIndex(of: $0) }.map { $0 + 1 })
        addCaption(L10n.t("settings.interface.dialogs"), 28, infoTop + 112, 464)
        add("STATIC", L10n.t("settings.interface.dialogStyle"), 0, 28, infoTop + 140, 120, 18)
        let dialogStyle = add("COMBOBOX", "", Self.dropList, 152, infoTop + 136, 220, 200, id: Control.dialogStyle.rawValue)
        fill(dialogStyle, DialogStyle.allCases.map(Self.dialogStyleName), selected: DialogStyle.allCases.firstIndex(of: original.interface.dialog))
        addCaption(L10n.t("settings.interface.appIcon"), 28, infoTop + 178, 464)
        add("STATIC", L10n.t("settings.interface.appIconColor"), 0, 28, infoTop + 206, 120, 18)
        let appIcon = add("COMBOBOX", "", Self.dropList, 152, infoTop + 202, 220, 260, id: Control.appIcon.rawValue)
        fill(appIcon, AppIconColor.allCases.map { L10n.t("value.appIcon.\($0.rawValue)") },
             selected: AppIconColor.allCases.firstIndex(of: original.interface.icon(installed: NativeApp.installedIcon)))
    }

    /// dialogStyleName is how Settings names a dialog style: the classic card, or drawn over the window like a terminal ask.
    static func dialogStyleName(_ style: DialogStyle) -> String {
        switch style {
        case .classic: L10n.t("settings.interface.dialogStyleClassic")
        case .terminal: L10n.t("settings.interface.dialogStyleTerminal")
        }
    }

    /// interface reads Interface's elements, session info, quick terminal size, dialog style and app icon, and Appearance's
    /// sidebar density.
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
        let dialogRow = row(.dialogStyle)
        interface.dialog = DialogStyle.allCases.indices.contains(dialogRow) ? DialogStyle.allCases[dialogRow] : .classic
        let iconRow = row(.appIcon)
        if AppIconColor.allCases.indices.contains(iconRow) { interface.setIcon(AppIconColor.allCases[iconRow], installed: NativeApp.installedIcon) }
        return interface
    }
}
