import Testing
@testable import agtermCore

struct PairingAddressDraftTests {
    private func shown(seed: String = "mac.local") -> PairingAddressDraft {
        var field = PairingAddressDraft()
        field.seed(seed)
        _ = field.started()
        field.arrived(host: seed)
        return field
    }

    @Test func textTypedWhileACodeIsPreparedStaysAndHidesTheCodeEvenWhenItMatchesTheOldOne() {
        var field = shown()
        field.submit("relay:2222")
        _ = field.started()
        field.type("mac.local")
        field.arrived(host: "relay")
        #expect(field.text == "mac.local")
        #expect(field.stale(showingCode: true))
    }

    @Test func aClearedFieldSubmittedAsksForTheDefaultAndShowsItsCode() {
        var field = shown()
        field.type("")
        field.submit(field.text)
        #expect(field.started() == "")
        field.arrived(host: "mac.local")
        #expect(field.text == "mac.local" && !field.stale(showingCode: true))
    }

    @Test func anOlderRequestsCodeArrivingBeforeTheNewOneStartsIsNotShownForIt() {
        var field = shown()
        field.submit("relay:2222")
        #expect(field.stale(showingCode: true))
        field.arrived(host: "mac.local")
        #expect(field.text == "relay:2222")
        #expect(field.stale(showingCode: true))
        _ = field.started()
        field.arrived(host: "relay")
        #expect(!field.stale(showingCode: true))
    }

    @Test func theSameAddressSubmittedAgainHidesTheEarlierRequestsCode() {
        var field = shown()
        field.submit("relay:2222")
        _ = field.started()
        field.submit("relay:2222")
        field.arrived(host: "relay")
        #expect(field.stale(showingCode: true))
        _ = field.started()
        field.arrived(host: "relay")
        #expect(!field.stale(showingCode: true))
    }
}
