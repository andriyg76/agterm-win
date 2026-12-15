import AgtermWinKit
import Testing
import agtermCore

struct NativeCustomCommandsTests {
    private let context = CommandContext(sessionID: "S1", sessionName: "build", sessionPWD: "C:\\src", windowID: "W1", pane: .right,
                                         selection: "a b", socket: "\\\\.\\pipe\\agterm")

    @Test func aCommandRunsUnderCmdWithItsTokensExpandedAndExported() {
        let command = CustomCommand(name: "note", command: "echo {AGT_SESSION_ID} {AGT_PANE} >> %TEMP%\\n.txt", shortcut: "")
        let launch = NativeCustomCommands.launch(command, context: context, directory: "C:\\src", cliDirectory: "C:\\agterm",
                                                 base: ["Path": "C:\\Windows", "ComSpec": "C:\\Windows\\cmd.exe", "AGT_PANE": "stale"])
        #expect(launch.commandLine == "\"C:\\Windows\\cmd.exe\" /d /s /c \"echo S1 right >> %TEMP%\\n.txt\"")
        #expect(launch.environment["AGT_SESSION_ID"] == "S1" && launch.environment["AGT_PANE"] == "right")
        #expect(launch.environment["AGT_SELECTION"] == "a b" && launch.environment["AGT_SOCKET"] == "\\\\.\\pipe\\agterm")
        #expect(launch.environment["Path"] == "C:\\agterm;C:\\Windows" && launch.directory == "C:\\src")
        #expect(NativeCustomCommands.launch(command, context: context, directory: "", cliDirectory: nil, base: [:]).directory == nil)
    }

    @Test func anOpenRuleGetsTheClickedFileInAGTPathAndRunsVerbatim() {
        let command = CustomCommand(name: "*.md", command: "code \"%AGT_PATH%\"", shortcut: "")
        let launch = NativeCustomCommands.launch(command, context: context, directory: nil, cliDirectory: nil,
                                                 base: ["ComSpec": "C:\\Windows\\cmd.exe"], openerPath: "C:\\src\\a.md")
        #expect(launch.environment["AGT_PATH"] == "C:\\src\\a.md")
        #expect(launch.commandLine == "\"C:\\Windows\\cmd.exe\" /d /s /c \"code \"%AGT_PATH%\"\"")
    }

    // umputun/agterm#1210 (#627): a clicked path:line gives the rule $AGT_LINE, empty when the click named no line
    @Test func anOpenRuleGetsTheClickedLineInAGTLine() {
        let command = CustomCommand(name: "*.go", command: "code -g \"%AGT_PATH%:%AGT_LINE%\"", shortcut: "")
        let lined = NativeCustomCommands.launch(command, context: context, directory: nil, cliDirectory: nil, base: [:],
                                                openerPath: "C:\\src\\main.go", openerLine: 42)
        #expect(lined.environment["AGT_LINE"] == "42")
        let bare = NativeCustomCommands.launch(command, context: context, directory: nil, cliDirectory: nil, base: [:],
                                               openerPath: "C:\\src\\main.go")
        #expect(bare.environment["AGT_LINE"] == "")
        #expect(NativeCustomCommands.launch(command, context: context, directory: nil, cliDirectory: nil, base: [:])
            .environment["AGT_LINE"] == nil)
    }

    @Test func onlyACommandNamingNoSessionTokenRunsWithoutASession() {
        #expect(NativeCustomCommands.sessionlessRefusal(CustomCommand(name: "rm", command: "del {AGT_SESSION_PWD}\\*", shortcut: ""))
            == "rm needs an active session")
        #expect(NativeCustomCommands.sessionlessRefusal(CustomCommand(name: "go", command: "agtermctl --socket %AGT_SOCKET% tree", shortcut: "")) == nil)
    }

    @Test func theFailurePanelIsASessionHudAtTheCommandsPlace() {
        let command = CustomCommand(name: "lint", command: "x", shortcut: "", errorHud: true, errorPosition: .bottomRight, errorPane: .right)
        let request = NativeCustomCommands.failureHud(command, sessionID: "S1", reason: "exit 2", detail: "boom", pane: command.errorPane)
        #expect(request.cmd == .sessionHudOpen && request.target == "S1")
        #expect(request.args?.message == CommandFailure.message(name: "lint", reason: "exit 2") && request.args?.detail == "boom")
        #expect(request.args?.pane == "right" && request.args?.position == "bottom-right" && request.args?.hideAfter == 10)
        #expect(NativeCustomCommands.failureHud(command, sessionID: "S1", reason: "exit 2", detail: nil, pane: nil).args?.pane == nil)
    }
}
