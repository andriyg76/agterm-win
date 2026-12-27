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

    // a development build's server is the line's x.y.0, which no release takes, so the line's first release replaces it
    @Test func aReleaseReplacesADevelopmentServerOfItsLine() {
        #expect(ServerUpdate.decide(installed: "0.50.0-agw.g1a2b3c4", release: "0.50.1", channel: nil)
            == .update(from: "0.50.0-agw.g1a2b3c4", to: "0.50.1-agw"))
        #expect(ServerUpdate.decide(installed: "0.50.0-agw.i903.g1a2b3c4", release: "0.49.2", channel: nil)
            == .upToDate(installed: "0.50.0-agw.i903.g1a2b3c4", latest: "0.49.2-agw"))
    }

    @Test func aDevelopmentBuildAndAPackagedCopyRefuse() {
        guard case .refused = ServerUpdate.decide(installed: "0.0.0", release: "0.48.0", channel: nil) else { Issue.record("0.0.0 updated"); return }
        guard case .refused(let reason) = ServerUpdate.decide(installed: "0.47.2-agw", release: "0.48.0", channel: "winget\n") else {
            Issue.record("a winget copy updated"); return
        }
        #expect(reason == "this agterm-server was installed with winget; update it with winget upgrade andriyg76.agterm-server-win")
        guard case .refused(let scoop) = ServerUpdate.decide(installed: "0.47.2-agw", release: "0.48.0", channel: "Scoop") else {
            Issue.record("a scoop copy updated"); return
        }
        #expect(scoop.hasSuffix("scoop update agterm-server-win"))
    }

    /// the words the installer and the package manifests write (#610), and the earlier spellings, which name the same tools
    @Test func eachChannelNamesItsOwnUpdate() {
        #expect(ServerUpdate.managerLine(channel: "installer").hasPrefix("the new release's installer"))
        #expect(ServerUpdate.managerLine(channel: "inno") == ServerUpdate.managerLine(channel: "installer"))
        #expect(ServerUpdate.managerLine(channel: "Chocolatey") == "choco upgrade agterm-server-win")
        #expect(ServerUpdate.managerLine(channel: "choco") == "choco upgrade agterm-server-win")
        guard case .refused(let installer) = ServerUpdate.decide(installed: "0.49.3-agw", release: "0.50.0", channel: "installer\r\n") else {
            Issue.record("an installer copy updated"); return
        }
        #expect(installer.hasPrefix("this agterm-server was installed with its installer; update it with the new release's installer"))
        guard case .refused(let other) = ServerUpdate.decide(installed: "0.49.3-agw", release: "0.50.0", channel: "nix") else {
            Issue.record("an unknown channel updated"); return
        }
        #expect(other == "this agterm-server was installed with nix; update it with the tool it names")
    }

    @Test func eachHostTakesItsOwnArchive() {
        #expect(ServerUpdate.assetName(serverVersion: "0.48.0-agw", platform: .linux, architecture: "x86_64") == "agterm-server-0.48.0-agw-linux-x86_64.tar.gz")
        #expect(ServerUpdate.assetName(serverVersion: "0.48.0-agw", platform: .windows, architecture: "aarch64") == "agterm-server-0.48.0-agw-windows-aarch64.zip")
    }
}
