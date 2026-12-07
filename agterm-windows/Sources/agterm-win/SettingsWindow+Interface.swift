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
                let box = add("BUTTON", element.displayName, Self.toggle, 28 + Int32(index % 2) * 244, top + 24 + Int32(index / 2) * 24, 220, 22,
                              id: Self.elementId(element))
                check(box, !original.interface.hidden.contains(element))
            }
            return top + 24 + Int32((elements.count + 1) / 2) * 24
        }
        let sidebarTop = elementBoxes("Title Bar", .titleBar, top: 48) + 16
        let infoTop = elementBoxes("Sidebar", .sidebar, top: sidebarTop) + 8
        add("STATIC", "Session info", 0, 28, infoTop + 4, 120, 18)
        let sessionInfo = add("COMBOBOX", "", Self.dropList, 152, infoTop, 220, 200, id: Control.sessionInfo.rawValue)
        fill(sessionInfo, SessionInfoDisplay.allCases.map(\.displayName),
             selected: SessionInfoDisplay.allCases.firstIndex(of: original.interface.infoDisplay))
        addCaption("Quick Terminal", 28, infoTop + 50, 464)
        add("STATIC", "Size", 0, 28, infoTop + 78, 120, 18)
        let quickSize = add("COMBOBOX", "", Self.dropList, 152, infoTop + 74, 220, 200, id: Control.quickSize.rawValue)
        fill(quickSize, ["Default"] + QuickTerminalMetrics.sizePercentChoices.map { "\($0)% of screen" },
             selected: original.interface.quickSizePercent.flatMap { QuickTerminalMetrics.sizePercentChoices.firstIndex(of: $0) }.map { $0 + 1 })
        addCaption("Dialogs", 28, infoTop + 124, 464)
        add("STATIC", "Style", 0, 28, infoTop + 152, 120, 18)
        let dialogStyle = add("COMBOBOX", "", Self.dropList, 152, infoTop + 148, 220, 200, id: Control.dialogStyle.rawValue)
        fill(dialogStyle, DialogStyle.allCases.map(Self.dialogStyleName), selected: DialogStyle.allCases.firstIndex(of: original.interface.dialog))
        addCaption("App Icon", 28, infoTop + 198, 464)
        add("STATIC", "Color", 0, 28, infoTop + 226, 120, 18)
        let appIcon = add("COMBOBOX", "", Self.dropList, 152, infoTop + 222, 220, 200, id: Control.appIcon.rawValue)
        fill(appIcon, AppIconColor.allCases.map(\.displayName),
             selected: AppIconColor.allCases.firstIndex(of: original.interface.icon(installed: NativeApp.installedIcon)))
    }

    /// dialogStyleName is how Settings names a dialog style: the classic card, or drawn over the window like a terminal ask.
    static func dialogStyleName(_ style: DialogStyle) -> String {
        switch style {
        case .classic: "Classic"
        case .terminal: "Terminal"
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
