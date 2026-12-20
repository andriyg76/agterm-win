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
        let banners = add("BUTTON", "Show Windows notifications", Self.toggle, 28, 48, 230, 22, id: Control.banners.rawValue)
        check(banners, notifications.banners)
        let sound = add("BUTTON", "Play the notification sound", Self.toggle, 28, 74, 230, 22, id: Control.sound.rawValue)
        check(sound, notifications.sound)
        EnableWindow(sound, notifications.banners ? true : false)
        check(add("BUTTON", "Count notifications beside a session's \u{25CF}", Self.toggle, 28, 100, 464, 22, id: Control.unseenCount.rawValue),
              notifications.unseenCount)
        check(add("BUTTON", "Show attention indicator", Self.toggle, 28, 126, 464, 22, id: Control.attentionIndicator.rawValue),
              notifications.attentionIndicator)
        add("STATIC", "Flash the taskbar button", 0, 272, 48, 220, 18)
        let flash = add("COMBOBOX", "", Self.dropList, 272, 68, 220, 200, id: Control.flash.rawValue)
        fill(flash, TaskbarFlash.allCases.map(\.title), selected: TaskbarFlash.allCases.firstIndex(of: notifications.flash))
        add("STATIC", "Snoozed sessions", 0, 28, 164, 220, 18)
        let wake = add("COMBOBOX", "", Self.dropList, 28, 184, 220, 200, id: Control.snoozeWakeMode.rawValue)
        fill(wake, Self.wakeModes.map(\.title), selected: Self.wakeModes.firstIndex { $0.mode == notifications.effectiveSnoozeWakeMode })
        add("STATIC", "What a snoozed session does when it is blocked or asks a question. Applies to new snoozes.", 0, 28, 214, 464, 36)
    }

    /// wakeModes are the Snoozed sessions choices, titled as a Mac's Settings titles them.
    private static let wakeModes: [(mode: SnoozeWakeMode, title: String)] = [
        (.quiet, "Stay quiet"), (.whileBlocked, "Show while blocked"), (.onBlocked, "Wake when blocked"),
    ]

    /// snoozeWakeMode is the picked mode as settings store it: nil for quiet, as a Mac's `setSnoozeWakeMode` keeps it.
    private var snoozeWakeMode: String? {
        let picked = row(.snoozeWakeMode)
        guard Self.wakeModes.indices.contains(picked) else { return original.notifications.snoozeWakeMode }
        let mode = Self.wakeModes[picked].mode
        return mode == .quiet ? nil : mode.rawValue
    }

    var notifications: NotificationSettings {
        let flashRow = row(.flash)
        return NotificationSettings(banners: checked(.banners), sound: checked(.sound),
                                    flash: TaskbarFlash.allCases.indices.contains(flashRow) ? TaskbarFlash.allCases[flashRow] : .untilFocused,
                                    unseenCount: checked(.unseenCount), attentionIndicator: checked(.attentionIndicator),
                                    snoozeWakeMode: snoozeWakeMode)
    }

    /// notificationsCommand answers Notifications' controls; false for another section's.
    func notificationsCommand(_ id: Int32, notification: Int32) -> Bool {
        guard id == Control.banners.rawValue, notification == BN_CLICKED else { return false }
        EnableWindow(item(.sound), checked(.banners) ? true : false)
        return true
    }
}
