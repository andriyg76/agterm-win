import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Notifications: Windows notifications and their sound, the unseen count, the attention indicator and the
/// taskbar flash.
extension SettingsWindow {
    func addNotifications() {
        let notifications = original.notifications
        let banners = add("BUTTON", L10n.t("settings.notifications.banners"), Self.toggle, 28, 48, 230, 22, id: Control.banners.rawValue)
        check(banners, notifications.banners)
        let sound = add("BUTTON", L10n.t("settings.notifications.sound"), Self.toggle, 28, 74, 230, 22, id: Control.sound.rawValue)
        check(sound, notifications.sound)
        EnableWindow(sound, notifications.banners ? true : false)
        check(add("BUTTON", L10n.t("settings.notifications.unseenCount"), Self.toggle, 28, 100, 464, 22, id: Control.unseenCount.rawValue),
              notifications.unseenCount)
        check(add("BUTTON", L10n.t("settings.notifications.attentionIndicator"), Self.toggle, 28, 126, 464, 22, id: Control.attentionIndicator.rawValue),
              notifications.attentionIndicator)
        add("STATIC", L10n.t("settings.notifications.flash"), 0, 272, 48, 220, 18)
        let flash = add("COMBOBOX", "", Self.dropList, 272, 68, 220, 200, id: Control.flash.rawValue)
        fill(flash, TaskbarFlash.allCases.map { L10n.t("value.taskbarFlash.\($0.rawValue)") }, selected: TaskbarFlash.allCases.firstIndex(of: notifications.flash))
    }

    var notifications: NotificationSettings {
        let flashRow = row(.flash)
        return NotificationSettings(banners: checked(.banners), sound: checked(.sound),
                                    flash: TaskbarFlash.allCases.indices.contains(flashRow) ? TaskbarFlash.allCases[flashRow] : .untilFocused,
                                    unseenCount: checked(.unseenCount), attentionIndicator: checked(.attentionIndicator))
    }

    /// notificationsCommand answers Notifications' controls; false for another section's.
    func notificationsCommand(_ id: Int32, notification: Int32) -> Bool {
        guard id == Control.banners.rawValue, notification == BN_CLICKED else { return false }
        EnableWindow(item(.sound), checked(.banners) ? true : false)
        return true
    }
}
