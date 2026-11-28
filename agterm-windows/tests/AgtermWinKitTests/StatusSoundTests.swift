import AgtermWinKit
import agtermCore
import Testing

struct StatusSoundTests {
    @Test func windowsMacAndAlertNamesResolveAndOthersDoNot() {
        #expect(StatusSound.alias(for: "default") == StatusSound.defaultAlias && StatusSound.alias(for: "beep") == StatusSound.defaultAlias)
        #expect(StatusSound.alias(for: "Reminder") == "Notification.Reminder")
        #expect(StatusSound.alias(for: "Glass") == "Notification.Default")
        #expect(StatusSound.alias(for: "Gong") == nil && StatusSound.alias(for: "reminder") == nil)
    }

    @Test func everyMacSoundMapsToAWindowsOne() {
        let macNames = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Hero", "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
                        "Glass"]
        #expect(Set(StatusSound.macNames.keys) == Set(macNames))
        #expect(macNames.allSatisfy { StatusSound.alias(for: $0) != nil })
    }

    @Test(arguments: [
        (status: AgentStatus.blocked, sound: String?.none, wasBlocked: false, played: String?.some("Reminder")),
        (status: .blocked, sound: nil, wasBlocked: true, played: nil),
        (status: .blocked, sound: "Mail", wasBlocked: true, played: "Mail"),
        (status: .active, sound: nil, wasBlocked: false, played: nil),
        (status: .completed, sound: "Glass", wasBlocked: false, played: "Glass"),
    ])
    func aStatusPlaysItsOwnSoundElseTheBlockedOneOnEnteringBlocked(status: AgentStatus, sound: String?, wasBlocked: Bool, played: String?) {
        let update = ControlSessionStatusUpdate(status: status, blink: nil, autoReset: nil, sound: sound)
        #expect(StatusSound.played(update, wasBlocked: wasBlocked, blockedDefault: "Reminder") == played)
        #expect(StatusSound.played(update, wasBlocked: false, blockedDefault: nil) == sound)
    }
}
