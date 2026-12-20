import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Notifications: Windows notifications and their sound, the unseen count and which keystroke clears it, the
/// attention indicator and the taskbar flash.
extension SettingsWindow {
    /// badgeResets are Badge reset's rows, as macOS lists them.
    static let badgeResets: [(reset: StatusReset, title: String)] = [(.firstKey, "On first key"), (.enter, "On Enter"), (.never, "Disabled")]

    func addNotifications() {
        let notifications = original.notifications
        let banners = add("BUTTON", "Show Windows notifications", Self.toggle, 28, 48, 230, 22, id: Control.banners.rawValue)
        check(banners, notifications.banners)
        add("STATIC", "Flash the taskbar button", 0, 272, 48, 220, 18)
        let flash = add("COMBOBOX", "", Self.dropList, 272, 68, 220, 200, id: Control.flash.rawValue)
        fill(flash, TaskbarFlash.allCases.map(\.title), selected: TaskbarFlash.allCases.firstIndex(of: notifications.flash))
        // the sound rides the banner, as a Mac's does, so it is chosen only while banners show
        add("STATIC", "Notification sound", 0, 28, 104, 220, 18)
        let sound = add("COMBOBOX", "", Self.dropList, 28, 124, 220, 200, id: Control.sound.rawValue)
        fill(sound, ["None"] + NotificationSound.choices.map(\.name), selected: soundRow(original.notifications))
        EnableWindow(sound, notifications.banners ? true : false)
        add("STATIC", "Badge reset", 0, 272, 104, 220, 18)
        let badgeReset = add("COMBOBOX", "", Self.dropList, 272, 124, 220, 200, id: Control.badgeReset.rawValue)
        fill(badgeReset, Self.badgeResets.map(\.title), selected: Self.badgeResets.firstIndex { $0.reset == notifications.effectiveBadgeReset })
        check(add("BUTTON", "Count notifications beside a session's \u{25CF}", Self.toggle, 28, 164, 464, 22, id: Control.unseenCount.rawValue),
              notifications.unseenCount)
        check(add("BUTTON", "Show attention indicator", Self.toggle, 28, 190, 464, 22, id: Control.attentionIndicator.rawValue),
              notifications.attentionIndicator)
    }

    /// soundRow is the sound picker's row for `notifications`: None while the sound is off, else the stored name's choice.
    private func soundRow(_ notifications: NotificationSettings) -> Int {
        guard notifications.sound else { return 0 }
        let choice = NotificationSound.choice(for: notifications.notificationSoundName)
        return (NotificationSound.choices.firstIndex { $0.name == choice } ?? 0) + 1
    }

    /// soundName is the sound as stored, nil for None and Default. A macOS name a Mac stored is kept while its row stays
    /// picked, as a stored cursor shape is.
    private var soundName: String? {
        let picked = row(.sound)
        guard picked > 0, picked <= NotificationSound.choices.count else { return nil }
        if picked == soundRow(original.notifications) { return original.notifications.notificationSoundName }
        return picked == 1 ? nil : NotificationSound.choices[picked - 1].name
    }

    var notifications: NotificationSettings {
        let flashRow = row(.flash), resetRow = row(.badgeReset)
        let reset = Self.badgeResets.indices.contains(resetRow) ? Self.badgeResets[resetRow].reset : .firstKey
        return NotificationSettings(banners: checked(.banners), sound: row(.sound) != 0,
                                    flash: TaskbarFlash.allCases.indices.contains(flashRow) ? TaskbarFlash.allCases[flashRow] : .untilFocused,
                                    unseenCount: checked(.unseenCount), attentionIndicator: checked(.attentionIndicator),
                                    snoozeWakeMode: original.notifications.snoozeWakeMode, notificationSoundName: soundName,
                                    badgeReset: reset == .firstKey ? nil : reset.rawValue)
    }

    /// notificationsCommand answers Notifications' controls; false for another section's.
    func notificationsCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.banners.rawValue where notification == BN_CLICKED:
            EnableWindow(item(.sound), checked(.banners) ? true : false)
        case Control.sound.rawValue where notification == CBN_SELCHANGE:
            // a pick plays at once, as a Mac's picker previews it
            let picked = row(.sound)
            if picked > 0, picked <= NotificationSound.choices.count { StatusSoundPlayer.previewAlias(NotificationSound.choices[picked - 1].event) }
        default: return false
        }
        return true
    }
}
