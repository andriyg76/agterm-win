import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct NotificationRulesTests {
    @Test func theSessionInViewDropsOnlyItsOwnProgramsNotifications() {
        #expect(!NotificationRules.delivers(.terminal, sessionInView: true, windowInFront: true))
        #expect(NotificationRules.delivers(.terminal, sessionInView: true, windowInFront: false))
        #expect(NotificationRules.delivers(.terminal, sessionInView: false, windowInFront: true))
        #expect(NotificationRules.delivers(.control, sessionInView: true, windowInFront: true))
        #expect(NotificationRules.tag(.terminal) != NotificationRules.tag(.control))
    }

    @Test func aToastNamesItsSessionAndEscapesText() {
        let toast = NotificationRules.toast(title: "Build <done>", body: "a & b", session: "api", sound: false)
        #expect(toast.contains("<text>Build &lt;done&gt;</text><text>a &amp; b</text><text placement=\"attribution\">api</text>"))
        #expect(toast.contains("<audio silent=\"true\"/>"))
        let untitled = NotificationRules.toast(title: "", body: "ready", session: "api", sound: true)
        #expect(untitled.contains("<text>api</text><text>ready</text></binding>") && !untitled.contains("audio"))
    }

    @Test func settingsSurviveAndAnOlderFileGetsTheDefaults() throws {
        let saved = NotificationSettings(banners: false, sound: false, flash: .once, unseenCount: false, attentionIndicator: true)
        #expect(try JSONDecoder().decode(NotificationSettings.self, from: JSONEncoder().encode(saved)) == saved)
        #expect(try JSONDecoder().decode(NotificationSettings.self, from: Data(#"{"flash": "sideways"}"#.utf8)) == NotificationSettings())
    }

    @Test func aToastPlaysThePickedSoundEventAndDefaultLeavesItToWindows() {
        let mail = NotificationRules.toast(title: "t", body: "b", session: "s", sound: true, soundName: "Mail")
        #expect(mail.contains("<audio src=\"ms-winsoundevent:Notification.Mail\"/>"))
        #expect(!NotificationRules.toast(title: "t", body: "b", session: "s", sound: true, soundName: "Default").contains("audio"))
        #expect(NotificationRules.toast(title: "t", body: "b", session: "s", sound: false, soundName: "Mail").contains("<audio silent=\"true\"/>"))
    }

    @Test func aMacSoundNamePlaysItsCounterpartAndAnUnknownOneTheDefault() {
        #expect(NotificationSound.choice(for: nil) == "Default")
        #expect(NotificationSound.choice(for: "Submarine") == "Mail")
        #expect(NotificationSound.event(for: "Tink") == "Notification.IM")
        #expect(NotificationSound.event(for: "Text message") == "Notification.SMS")
        #expect(NotificationSound.choice(for: "Gong") == "Default")
        let macNames = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink"]
        #expect(Set(NotificationSound.macNames.keys) == Set(macNames))
        #expect(NotificationSound.macNames.values.allSatisfy { name in NotificationSound.choices.contains { $0.name == name } })
    }

    @Test func badgeResetAndTheSoundKeepTheMacsKeys() throws {
        let saved = NotificationSettings(notificationSoundName: "Glass", badgeReset: "enter")
        let json = try #require(String(data: JSONEncoder().encode(saved), encoding: .utf8))
        #expect(json.contains("\"notificationSoundName\":\"Glass\"") && json.contains("\"badgeReset\":\"enter\""))
        #expect(try JSONDecoder().decode(NotificationSettings.self, from: Data(json.utf8)) == saved)
        #expect(saved.effectiveBadgeReset == .enter)
        #expect(NotificationSettings().effectiveBadgeReset == .firstKey)
        #expect(NotificationSettings(badgeReset: "sideways").effectiveBadgeReset == .firstKey)
    }
}
