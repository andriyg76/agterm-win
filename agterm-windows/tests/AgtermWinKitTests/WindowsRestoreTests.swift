import AgtermWinKit
import Foundation
import Testing
import agtermCore

struct WindowsRestoreTests {
    private func process(_ pid: UInt32, _ parent: UInt32, _ executable: String) -> WindowsRestore.Process {
        WindowsRestore.Process(pid: pid, parent: parent, executable: executable)
    }

    @Test func theForegroundIsTheShellsNewestChildNotWhatThatStarted() {
        let snapshot = [process(10, 1, "pwsh.exe"), process(11, 10, "conhost.exe"), process(12, 10, "git.exe"),
                        process(13, 12, "less.exe"), process(14, 10, "node.exe")]
        #expect(WindowsRestore.foreground(of: 10, in: snapshot) == 14)
        #expect(WindowsRestore.foreground(of: 10, in: Array(snapshot.prefix(4))) == 12)
        #expect(WindowsRestore.foreground(of: 10, in: [process(10, 1, "cmd.exe"), process(11, 10, "OpenConsole.exe")]) == nil)
    }

    @Test func gitBashsLauncherIsWalkedThroughToItsRealShell() {
        let launcher = process(10, 1, #"C:\Program Files\Git\bin\bash.exe"#)
        let shell = process(11, 10, #"C:\Program Files\Git\usr\bin\bash.exe"#)
        #expect(WindowsRestore.foreground(of: 10, in: [launcher, shell, process(12, 11, "vim.exe")]) == 12)
        #expect(WindowsRestore.foreground(of: 10, in: [launcher, shell]) == nil)
    }

    @Test func aShellAtItsPromptSavesNothing() {
        #expect(WindowsRestore.capture([#"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"#, "-NoLogo"]) == nil)
        #expect(WindowsRestore.capture(["cmd.exe", "/d"]) == nil)
        #expect(WindowsRestore.capture(["cmd.exe", "/d", "/s", "/c", "npm run dev"]) == ["cmd.exe", "/d", "/s", "/c", "npm run dev"])
        #expect(WindowsRestore.capture(["vim.exe", "notes.md"]) == ["vim.exe", "notes.md"])
        #expect(WindowsRestore.capture([]) == nil)
    }

    @Test func theDenylistMatchesAProgramByItsName() {
        #expect(WindowsRestore.name(#"C:\Program Files\Vim\vim91\VIM.EXE"#) == "vim")
        #expect(!WindowsRestore.shouldRestore([#"C:\Program Files\Vim\vim91\vim.exe"#, "a.txt"], denylist: ["vim"]))
        #expect(WindowsRestore.shouldRestore(["git.exe", "log"], denylist: ["vim"]))
        #expect(!WindowsRestore.shouldRestore(["git.exe", "log\u{1B}[A"], denylist: []))
    }

    @Test func powerShellReplaysTheCommandAndKeepsItsPrompt() throws {
        let line = try #require(ShellIntegration.commandLine("pwsh.exe -NoLogo", replaying: [#"C:\tools\it's.exe"#, "a b"]))
        #expect(line.hasPrefix("pwsh.exe -NoLogo -NoExit -EncodedCommand "))
        let script = try #require(Data(base64Encoded: String(line.split(separator: " ").last!)))
        let units = stride(from: 0, to: script.count, by: 2).map { UInt16(script[$0]) | UInt16(script[$0 + 1]) << 8 }
        let text = String(decoding: units, as: UTF16.self)
        #expect(text.contains("]9;9;") && text.hasSuffix(#"& 'C:\tools\it''s.exe' 'a b'"#))
        #expect(ShellIntegration.commandLine("powershell.exe -File build.ps1", replaying: ["git.exe"]) == nil)
    }

    @MainActor @Test func aLaunchArmsACapturedCommandOnce() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("windows-restore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let first = LocalWindow.load(stateDirectory: state, legacy: [], legacySelected: nil).store
        let session = try #require(first.addSession(toWorkspace: first.rootWorkspace!.id, cwd: "", command: "cmd.exe", select: false))
        session.foregroundCommand = ["ping.exe", "-t", "127.0.0.1"]
        #expect(first.saveChecked())
        let relaunch = LocalWindow.load(stateDirectory: state, legacy: [], legacySelected: nil).store
        #expect(relaunch.session(withID: session.id)?.pendingForegroundCommand == ["ping.exe", "-t", "127.0.0.1"])
        let again = LocalWindow.load(stateDirectory: state, legacy: [], legacySelected: nil).store
        #expect(again.session(withID: session.id)?.pendingForegroundCommand == nil)
    }

    @Test func gitBashReplaysTheCommandThenALoginShell() throws {
        let line = try #require(ShellIntegration.commandLine(#""C:\Program Files\Git\bin\bash.exe" --login -i"#, replaying: ["vim.exe", "a b"]))
        #expect(line.hasPrefix(#""C:\Program Files\Git\bin\bash.exe" --login -i -c ""#))
        #expect(line.contains("vim.exe") && line.contains("'a b'") && line.hasSuffix(#"; exec bash --login -i""#))
        #expect(ShellIntegration.commandLine(#"C:\Windows\System32\bash.exe"#, replaying: ["vim"]) == nil)
    }

    @Test func cmdReplaysTheCommandAfterItsPrompt() {
        #expect(ShellIntegration.commandLine("cmd.exe", replaying: ["ping.exe", "-t", "a&b"])
            == #"cmd.exe /k prompt $e]9;9;$P$e\$P$G&ping.exe -t "a&b""#)
        #expect(ShellIntegration.commandLine("cmd.exe", replaying: ["echo", "%PATH%"]) == nil)
        #expect(ShellIntegration.commandLine("cmd.exe /k", replaying: ["ping.exe"]) == nil)
        #expect(ShellIntegration.commandLine("wsl.exe -d Ubuntu", replaying: ["vim"]) == nil)
    }

    @Test func aPinWinsOverTheCaptureAndAnEmptyPinStartsAPlainShell() {
        #expect(WindowsRestore.paneRun(pin: "npm run dev", capture: ["git.exe", "log"], denylist: []) == .line("npm run dev"))
        #expect(WindowsRestore.paneRun(pin: "", capture: ["git.exe", "log"], denylist: []) == nil)
        #expect(WindowsRestore.paneRun(pin: nil, capture: ["git.exe", "log"], denylist: []) == .replay(["git.exe", "log"]))
        #expect(WindowsRestore.paneRun(pin: "vim a.txt", capture: nil, denylist: ["vim"]) == .line("vim a.txt"))
        #expect(WindowsRestore.paneRun(pin: nil, capture: ["vim.exe"], denylist: ["vim"]) == nil)
    }

    @Test func aPinnedLineRunsInTheShellsOwnSyntax() throws {
        let pwsh = try #require(ShellIntegration.commandLine("pwsh.exe", running: "Get-Date; npm run dev"))
        let script = try #require(Data(base64Encoded: String(pwsh.split(separator: " ").last!)))
        let units = stride(from: 0, to: script.count, by: 2).map { UInt16(script[$0]) | UInt16(script[$0 + 1]) << 8 }
        #expect(String(decoding: units, as: UTF16.self).hasSuffix("\nGet-Date; npm run dev"))
        #expect(ShellIntegration.commandLine("cmd.exe", running: "ping -t %HOST%") == #"cmd.exe /k prompt $e]9;9;$P$e\$P$G&ping -t %HOST%"#)
        let bash = try #require(ShellIntegration.commandLine(#""C:\Program Files\Git\bin\bash.exe" --login -i"#, running: "make watch"))
        #expect(bash.contains("make watch") && bash.hasSuffix(#"exec bash --login -i""#))
        #expect(ShellIntegration.commandLine("wsl.exe -d Ubuntu", running: "htop") == nil)
        #expect(ShellIntegration.commandLine("cmd.exe", running: "  ") == nil)
        #expect(ShellIntegration.commandLine("wsl.exe -d Ubuntu", run: .line("htop")) == ShellIntegration.commandLine("wsl.exe -d Ubuntu"))
    }

    @Test func aCaptureIsDroppedOnlyForAWindowsFolderThatIsGone() {
        let none: (String) -> Bool = { _ in false }
        #expect(WindowsRestore.directoryIsGone(#"C:\gone\build"#, exists: none))
        #expect(WindowsRestore.directoryIsGone("d:/gone", exists: none))
        #expect(WindowsRestore.directoryIsGone(#"\\nas\share\gone"#, exists: none))
        #expect(!WindowsRestore.directoryIsGone(#"C:\work"#, exists: { _ in true }))
        for path in ["/home/u/proj", "~/proj", #"\\wsl.localhost\Ubuntu\home\u"#, "", "C:"] {
            #expect(!WindowsRestore.directoryIsGone(path, exists: none), "\(path)")
        }
        #expect(WindowsRestore.directoryIsGone(NSTemporaryDirectory() + "agterm-gone-\(UUID().uuidString)"))
        #expect(!WindowsRestore.directoryIsGone(NSTemporaryDirectory()))
    }
}
