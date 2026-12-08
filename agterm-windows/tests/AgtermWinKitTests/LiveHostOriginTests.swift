import AgtermWinKit
import Testing
import agtermCore

struct LiveHostOriginTests {
    private func version(_ live: Bool?) -> ControlResponse {
        var result = ControlResult()
        if let live { result.macCatalog = CatalogVersions(server: "0.46.0", protocolVersion: 1, catalog: 1, live: live) }
        return ControlResponse(ok: true, result: result)
    }

    @Test func aLiveHostListsItsWindowsAndAnyOtherAnswerIsAgtermServer() {
        #expect(LiveHostOrigin.step(version(true), host: "mac", requested: nil, knownLive: false) == .listWindows)
        #expect(LiveHostOrigin.step(version(nil), host: "box", requested: nil, knownLive: false) == .server)
        #expect(LiveHostOrigin.step(version(nil), host: "box", requested: "1a2b", knownLive: false)
            == .refused("box runs agterm-server, which has no windows to name"))
        #expect(LiveHostOrigin.step(version(false), host: "mac", requested: nil, knownLive: false)
            == .refused(OriginCatalogRefusal.notLive.message(host: "mac")))
    }

    @Test func aSilentHostIsAgtermServerUnlessItIsKnownLiveOrAWindowWasNamed() {
        #expect(LiveHostOrigin.step(nil, host: "box", requested: nil, knownLive: false) == .server)
        #expect(LiveHostOrigin.step(nil, host: "mac", requested: nil, knownLive: true) == .refused("mac did not answer"))
        #expect(LiveHostOrigin.step(nil, host: "mac", requested: "1a2b", knownLive: false) == .refused("mac did not answer"))
    }
}
