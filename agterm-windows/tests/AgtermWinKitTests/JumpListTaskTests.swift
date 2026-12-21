import AgtermWinKit
import Testing

struct JumpListTaskTests {
    @Test func aTaskRoundTripsThroughItsArguments() {
        for task in JumpListTask.allCases {
            let line = ["agterm.exe"] + task.arguments.split(separator: " ").map(String.init)
            #expect(JumpListTask.parse(line) == task)
        }
    }

    @Test func anUnknownOrMissingTaskIsNone() {
        #expect(JumpListTask.parse(["agterm.exe"]) == nil)
        #expect(JumpListTask.parse(["agterm.exe", "--task"]) == nil)
        #expect(JumpListTask.parse(["agterm.exe", "--task", "reboot"]) == nil)
    }

    @Test func aCommandAfterTheSeparatorKeepsItsOwnTaskFlag() {
        #expect(JumpListTask.parse(["agterm.exe", "--", "tool.exe", "--task", "new-session"]) == nil)
        #expect(JumpListTask.parse(["agterm.exe", "--task", "dashboard", "--", "tool.exe", "--task", "new-session"]) == .dashboard)
    }

    @Test func theEntriesListEveryTaskInTheDockMenusOrder() {
        let lines = JumpListTask.entries.split(separator: "\n").map(String.init)
        #expect(lines == ["New Session\t--task new-session", "New Window\t--task new-window",
                          "Quick Terminal\t--task quick-terminal", "Dashboard\t--task dashboard",
                          "Recent Sessions\t--task recent-sessions", "Sessions Needing Attention\t--task attention"])
    }

    @Test func theWindowNameIgnoresCaseSlashesAndATrailingSeparator() {
        let name = JumpListTask.windowName(stateDirectory: "C:\\Users\\Me\\AppData\\Local\\agterm")
        #expect(JumpListTask.windowName(stateDirectory: "c:/users/me/appdata/local/agterm/") == name)
        #expect(name == "agterm-app c:\\users\\me\\appdata\\local\\agterm")
        #expect(JumpListTask.windowName(stateDirectory: "C:\\") == "agterm-app c:\\")
    }
}
