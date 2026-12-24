@testable import AgtermWinKit
import Testing

struct EnvironmentRefreshTests {
    @Test func aFolderAddedToTheSavedPathReachesAgterm() {
        let before = ["Path": #"C:\Windows;C:\Tools"#], now = ["Path": #"C:\Windows;C:\Tools;C:\Users\me\.local\bin"#]
        let wanted: [String: String?] = ["Path": now["Path"]]
        #expect(EnvironmentRefresh.changes(process: before, before: before, now: now) == wanted)
        // started from a shell with a folder of its own, under another spelling of the name
        #expect(EnvironmentRefresh.changes(process: ["PATH": #"D:\own;C:\windows\;C:\Tools"#], before: before, now: now)
            == ["PATH": #"D:\own;C:\windows\;C:\Tools;C:\Users\me\.local\bin"#])
    }

    @Test func aFolderRemovedFromTheSavedPathLeavesAndOnesOwnStays() {
        #expect(EnvironmentRefresh.merged(#"D:\own;C:\A;C:\B"#, before: #"C:\A;C:\B"#, now: #"C:\B"#) == #"D:\own;C:\B"#)
        #expect(EnvironmentRefresh.merged(#"C:\B;C:\A"#, before: #"C:\A"#, now: #"C:\A;C:\B"#) == #"C:\B;C:\A"#)
    }

    @Test func onlyVariablesAgtermDidNotChangeFollowTheSavedOnes() {
        let changes = EnvironmentRefresh.changes(process: ["A": "1", "B": "mine", "OLD": "x", "AGTERM_STATE_DIR": "s"],
                                                 before: ["A": "1", "B": "1", "OLD": "x"], now: ["a": "2", "B": "2", "NEW": "n"])
        let expected: [String: String?] = ["A": "2", "OLD": nil, "NEW": "n"]
        #expect(changes == expected)
        #expect(EnvironmentRefresh.changes(process: ["A": "1"], before: ["A": "1"], now: ["A": "1"]).isEmpty)
    }
}
