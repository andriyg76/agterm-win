import Testing
@testable import agtermCore

/// #848: Pair Phone names the host the phone is paired with, and says so before any code is made.
struct PhonePairingHostTests {
    @Test func theMenuNamesTheHostNotTheWindow() {
        #expect(PhonePairingHost.thisPC.menuTitle == "Pair Phone with This PC\u{2026}")
        #expect(PhonePairingHost.local(noun: "Mac").menuTitle == "Pair Phone with This Mac\u{2026}")
        #expect(PhonePairingHost.server("build-box").menuTitle == "Pair Phone with build-box\u{2026}")
    }

    @Test func everyStepNamesTheHostTheSameWay() {
        #expect(PhonePairingHost.thisPC.name == "this PC")
        #expect(PhonePairingHost.server("build-box").name == "agterm-server on build-box")
        #expect(PhonePairingHost.server("build-box").introductionTitle == "Pair a phone with agterm-server on build-box")
    }

    @Test func theLocalIntroductionSaysWhatThePhoneCanOpenAndHowItEnds() {
        let message = PhonePairingHost.thisPC.introductionMessage
        #expect(message.hasPrefix("The phone is paired with this PC, not with this window."))
        #expect(message.contains("every session and window this PC shows to other hosts, now and later"))
        #expect(message.contains("Settings \u{25B8} Phones"))
        #expect(!message.contains("agtermctl phone"))
    }

    @Test func aServerIntroductionKeepsTheServerAndThisComputerApart() {
        let message = PhonePairingHost.server("build-box").introductionMessage
        #expect(message.hasPrefix("The phone is paired with agterm-server on build-box, not with this window."))
        #expect(message.contains("does not reach this computer's own sessions"))
        #expect(message.contains("agtermctl phone on build-box"))
        #expect(!message.contains("Settings \u{25B8} Phones"))
    }
}
