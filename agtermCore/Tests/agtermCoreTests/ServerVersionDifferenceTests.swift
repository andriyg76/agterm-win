import Foundation
import Testing
@testable import agtermCore

struct ServerVersionDifferenceTests {
    @Test func theSameVersionNeedsNoQuestion() {
        #expect(ServerVersionDifference.compare(installed: "0.45.5-agw", shipped: "0.45.5-agw") == .same)
        #expect(ServerVersionDifference.resolve(installed: "0.45.5-agw.1", shipped: "0.45.5-agw.1", policy: .replace) == .same)
    }

    @Test(arguments: [("0.45.4-agw", "0.45.5-agw"), ("0.44.9-agw.1", "0.45.0-agw.1"), ("0.45.5", "0.46.0"),
                      ("0.45.5-agw.pre1", "1.0.0-agw.pre1")])
    func anOlderServerWithTheSameSuffixDefaultsToUpdating(installed: String, shipped: String) {
        #expect(ServerVersionDifference.compare(installed: installed, shipped: shipped) == .ask(defaultUpdate: true))
    }

    @Test func aNewerServerWithTheSameSuffixHasNoDefault() {
        #expect(ServerVersionDifference.compare(installed: "0.45.10-agw", shipped: "0.45.9-agw") == .ask(defaultUpdate: nil))
    }

    @Test(arguments: [("0.45.6-agw.1", "0.45.6-agw.2"), ("0.45.0-agw", "0.45.6-agw.pre1"), ("0.45.0", "0.45.0-agw"),
                      ("0.44.0-agw.1", "0.45.0-agw.pre2"), ("0.45.0-agw.pre1", "0.45.0-agw.1"), ("dev", "0.45.0-agw"),
                      ("0.50.0-agw.g1a2b3c4", "0.50.0-agw.g7654321"), ("0.49.1-agw", "0.50.0-agw.g1a2b3c4")])
    func aDifferentSuffixAlwaysAsksWithNoDefault(installed: String, shipped: String) {
        #expect(ServerVersionDifference.compare(installed: installed, shipped: shipped) == .ask(defaultUpdate: nil))
    }

    @Test func alwaysReplaceAnswersEveryDifference() {
        #expect(ServerVersionDifference.resolve(installed: "0.46.0-agw", shipped: "0.45.0-agw", policy: .replace) == .replace)
        #expect(ServerVersionDifference.resolve(installed: "0.45.0-agw.1", shipped: "0.45.0-agw.2", policy: .replace) == .replace)
    }

    @Test func updateOlderReplacesOnlyAnOlderServerWithTheSameSuffix() {
        #expect(ServerVersionDifference.resolve(installed: "0.44.0-agw", shipped: "0.45.0-agw", policy: .older) == .replace)
        #expect(ServerVersionDifference.resolve(installed: "0.46.0-agw", shipped: "0.45.0-agw", policy: .older) == .keep)
        #expect(ServerVersionDifference.resolve(installed: "0.44.0-agw.1", shipped: "0.45.0-agw.2", policy: .older) == .keep)
    }

    @Test func askLeavesTheQuestion() {
        #expect(ServerVersionDifference.resolve(installed: "0.44.0-agw", shipped: "0.45.0-agw", policy: .ask) == .ask(defaultUpdate: true))
    }
}

struct ServerInstallDecisionTests {
    @Test func noServerOrTheSameVersionInstalls() {
        #expect(ServerInstall.decision(installed: nil, shipped: "0.45.0-agw", destination: "Ubuntu", ifDifferent: nil) == .install)
        #expect(ServerInstall.decision(installed: "0.45.0-agw", shipped: "0.45.0-agw", destination: "Ubuntu", ifDifferent: nil) == .install)
    }

    @Test func anotherVersionWithoutTheFlagIsRefusedNamingBoth() {
        #expect(ServerInstall.decision(installed: "0.44.0-agw", shipped: "0.45.0-agw", destination: "Ubuntu", ifDifferent: nil)
            == .refuse("agterm-server 0.44.0-agw is installed on Ubuntu; this agterm-win ships 0.45.0-agw. Pass --if-different replace, keep or older"))
    }

    @Test func theFlagAnswersADifference() {
        #expect(ServerInstall.decision(installed: "0.46.0-agw", shipped: "0.45.0-agw", destination: "U", ifDifferent: .replace) == .install)
        #expect(ServerInstall.decision(installed: "0.44.0-agw", shipped: "0.45.0-agw", destination: "U", ifDifferent: .keep)
            == .keep(installed: "0.44.0-agw"))
        #expect(ServerInstall.decision(installed: "0.44.0-agw", shipped: "0.45.0-agw", destination: "U", ifDifferent: .older) == .install)
        #expect(ServerInstall.decision(installed: "0.45.0-agw.1", shipped: "0.45.0-agw.2", destination: "U", ifDifferent: .older)
            == .keep(installed: "0.45.0-agw.1"))
    }

    @Test func theInstalledVersionComesFromTheServersVersionReply() {
        let reply = Data(#"{"ok":true,"result":{"versions":{"server":"0.45.0-agw.pre1","protocol":3,"catalog":2}}}"#.utf8)
        #expect(ServerInstall.installedVersion(versionReply: reply) == "0.45.0-agw.pre1")
        #expect(ServerInstall.installedVersion(versionReply: Data(#"{"ok":false,"error":"x"}"#.utf8)) == nil)
        #expect(ServerInstall.installedVersion(versionReply: Data("sh: agtermctl: not found".utf8)) == nil)
    }
}
