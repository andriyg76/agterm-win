import Testing
@testable import agtermCore

struct ServerUpdateTests {
    @Test func aReleaseReplacesALowerBaseAndAnIntermediateOfItsOwn() {
        #expect(ServerUpdate.decide(installed: "0.47.2-agw", release: "0.48.0", channel: nil) == .update(from: "0.47.2-agw", to: "0.48.0-agw"))
        #expect(ServerUpdate.decide(installed: "0.48.0-agw.pre1", release: "0.48.0", channel: nil) == .update(from: "0.48.0-agw.pre1", to: "0.48.0-agw"))
        #expect(ServerUpdate.decide(installed: "0.48.0-agw.2", release: "0.48.0", channel: nil) == .update(from: "0.48.0-agw.2", to: "0.48.0-agw"))
        #expect(ServerUpdate.decide(installed: "0.48.0-agw", release: "0.48.0", channel: nil) == .upToDate(installed: "0.48.0-agw", latest: "0.48.0-agw"))
        #expect(ServerUpdate.decide(installed: "0.49.0-agw.pre1", release: "0.48.0", channel: nil) == .upToDate(installed: "0.49.0-agw.pre1", latest: "0.48.0-agw"))
    }

    @Test func aDevelopmentBuildAndAPackagedCopyRefuse() {
        guard case .refused = ServerUpdate.decide(installed: "0.0.0", release: "0.48.0", channel: nil) else { Issue.record("0.0.0 updated"); return }
        guard case .refused(let reason) = ServerUpdate.decide(installed: "0.47.2-agw", release: "0.48.0", channel: "winget\n") else {
            Issue.record("a winget copy updated"); return
        }
        #expect(reason.hasSuffix("winget upgrade andriyg76.agterm-server"))
        guard case .refused(let scoop) = ServerUpdate.decide(installed: "0.47.2-agw", release: "0.48.0", channel: "Scoop") else {
            Issue.record("a scoop copy updated"); return
        }
        #expect(scoop.hasSuffix("scoop update agterm-server"))
    }

    @Test func eachHostTakesItsOwnArchive() {
        #expect(ServerUpdate.assetName(serverVersion: "0.48.0-agw", platform: .linux, architecture: "x86_64") == "agterm-server-0.48.0-agw-linux-x86_64.tar.gz")
        #expect(ServerUpdate.assetName(serverVersion: "0.48.0-agw", platform: .windows, architecture: "aarch64") == "agterm-server-0.48.0-agw-windows-aarch64.zip")
    }
}
