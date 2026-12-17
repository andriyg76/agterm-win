import Foundation
import Testing
import agtermCore
@testable import AgtermServerKit

struct ServerSelfUpdateTests {
    @Test func aReleaseReplacesItsOwnIntermediateBuildsAndNeverDowngrades() {
        #expect(ServerSelfUpdate.isNewer("0.47.3-agw", than: "0.47.3-agw.pre2"))
        #expect(ServerSelfUpdate.isNewer("0.47.3-agw", than: "0.47.3-agw.1"))
        #expect(ServerSelfUpdate.isNewer("0.47.10-agw", than: "0.47.9-agw"))
        #expect(!ServerSelfUpdate.isNewer("0.47.3-agw", than: "0.47.3-agw"))
        #expect(!ServerSelfUpdate.isNewer("0.47.2-agw", than: "0.47.3-agw.pre1"))
        #expect(!ServerSelfUpdate.isNewer("0.47.2-agw", than: "0.47.10-agw"))
    }

    @Test func eachPlatformTakesItsOwnArchiveAndAReleaseWithoutChecksumsIsRefused() throws {
        let base = try #require(URL(string: "https://example.test/"))
        let names = ["agterm-server-0.47.3-agw-linux-aarch64.tar.gz", "agterm-server-0.47.3-agw-windows-x86_64.zip",
                     ServerInstall.checksumFile]
        let release = ReleaseFeed.Release(version: "0.47.3", page: base,
                                          assets: Dictionary(uniqueKeysWithValues: names.map { ($0, base.appendingPathComponent($0)) }))
        let linux = ServerSelfUpdate.plan(installed: "0.47.2-agw", release: release, platform: .linux, architecture: "aarch64")
        #expect(linux == .update(installed: "0.47.2-agw", latest: "0.47.3-agw", asset: names[0], archive: base.appendingPathComponent(names[0]),
                                 checksums: base.appendingPathComponent(names[2])))
        let windows = ServerSelfUpdate.plan(installed: "0.47.2-agw", release: release, platform: .windows, architecture: "x86_64")
        guard case .update(_, _, let asset, _, _) = windows else { Issue.record("\(windows)"); return }
        #expect(asset == names[1])
        let unsummed = ReleaseFeed.Release(version: "0.47.3", page: base, assets: [names[0]: base])
        guard case .refuse = ServerSelfUpdate.plan(installed: "0.47.2-agw", release: unsummed, platform: .linux, architecture: "aarch64")
        else { Issue.record("installed without a checksum file"); return }
    }
}
