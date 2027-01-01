import AgtermWinKit
import Testing
import agtermCore

/// #848: Window ▸ Pair Phone names the host (PhonePairingHost, agtermCore), and its first step is a Continue/Cancel dialog.
struct PairingHostTests {
    @Test func theMenuItemNamesTheHostNotTheWindow() {
        let local = NativeMenu.windows([], canDelete: false, canPairPhone: true)
        let server = NativeMenu.windows([], canDelete: false, canPairPhone: false, pairingHost: .server("build-box"))
        let pick = NativeMenu.Pick.command(.pairPhone)
        #expect(local.first { $0.pick == pick }?.title == "Pair Phone with This PC\u{2026}")
        #expect(local.first { $0.pick == pick }?.enabled == true)
        #expect(server.first { $0.pick == pick }?.title == "Pair Phone with build-box\u{2026}")
        #expect(server.first { $0.pick == pick }?.enabled == false)
        // the menu item comes from the catalog, not from the core's English
        #expect(PhonePairingHost.thisPC.menuItem == L10n.t("menu.command.pairPhone"))
        #expect(PhonePairingHost.server("build-box").menuItem == L10n.t("menu.pairPhoneWith", ["server": "build-box"]))
    }

    @Test func theFirstStepIsContinueOrCancel() {
        let dialog = PhonePairingHost.server("build-box").introduction
        #expect(dialog.title == "Pair a phone with agterm-server on build-box")
        #expect(dialog.message == PhonePairingHost.server("build-box").introductionMessage)
        #expect(dialog.buttons.map(\.id) == ["continue", "cancel"])
        #expect(dialog.defaultID == "continue" && dialog.cancelID == "cancel")
    }

    @MainActor @Test func laterStepsNameTheHostAsTheFirstDoes() {
        let host = PhonePairingHost.server("build-box").name
        let added = PhonePairingDialogs.dialog(.added("iPhone"), host: host, address: "", port: 22, user: "me")
        #expect(added.title == "iPhone was added. It can now open your sessions on agterm-server on build-box.")
        let preparing = PhonePairingDialogs.dialog(.preparing, host: host, address: "", port: 22, user: "me")
        #expect(preparing.title == "Pair a phone with agterm-server on build-box")
    }
}
