import AgtermWinKit
import Foundation
import Testing

struct SessionNamingTests {
    @Test func aCustomNameWinsThenTheTitleThenTheFolderThenTheProfile() {
        #expect(SessionNaming.displayName(customName: "build", title: "vim", directory: #"C:\dev\agterm"#, fallback: "PowerShell") == "build")
        #expect(SessionNaming.displayName(customName: "  ", title: "vim", directory: #"C:\dev\agterm"#, fallback: "PowerShell") == "vim")
        #expect(SessionNaming.displayName(customName: nil, title: nil, directory: #"C:\dev\agterm"#, fallback: "PowerShell") == "agterm")
        #expect(SessionNaming.displayName(customName: nil, title: "", directory: nil, fallback: "PowerShell") == "PowerShell")
    }

    @Test func conPTYsExecutableTitleIsNotAName() {
        #expect(SessionNaming.programTitle(#"C:\WINDOWS\System32\WindowsPowerShell\v1.0\powershell.exe"#) == nil)
        #expect(SessionNaming.programTitle(#"Administrator: C:\Windows\system32\cmd.exe"#) == nil)
        #expect(SessionNaming.programTitle("✳ Claude Code") == "✳ Claude Code")
        #expect(SessionNaming.programTitle("a\u{7}b") == "ab")
    }

    @Test func reportedDirectoriesDecode() {
        #expect(SessionNaming.directory(fromReported: "file://host/C:/Users/me/My%20Projects") == "C:/Users/me/My Projects")
        #expect(SessionNaming.directory(fromReported: "file:///home/me/dev") == "/home/me/dev")
        #expect(SessionNaming.directory(fromReported: "kitty-shell-cwd://box/home/me/50%25 off") == "/home/me/50%25 off")
        #expect(SessionNaming.directory(fromReported: #""C:\dev\agterm""#) == #"C:\dev\agterm"#)
        #expect(SessionNaming.directory(fromReported: "") == nil)
    }

    @Test func folderNamesKeepRoots() {
        #expect(SessionNaming.folderName(#"C:\dev\agterm\"#) == "agterm")
        #expect(SessionNaming.folderName(#"C:\"#) == "C:")
        #expect(SessionNaming.folderName("/") == "/")
        #expect(SessionNaming.folderName(#"\\server\share\logs"#) == "logs")
    }

    @Test func aBlankRenameRestoresTheAutomaticName() {
        #expect(SessionNaming.customName("  ") == nil)
        #expect(SessionNaming.customName(" logs\n") == "logs")
    }

    @Test func bareShellsGetTheDirectoryReport() {
        let powerShell = ShellIntegration.commandLine("powershell.exe -NoLogo")
        #expect(powerShell.hasPrefix("powershell.exe -NoLogo -NoExit -EncodedCommand "))
        let script = try! #require(Data(base64Encoded: String(powerShell.split(separator: " ").last!)))
        let units = stride(from: 0, to: script.count, by: 2).map { UInt16(script[$0]) | UInt16(script[$0 + 1]) << 8 }
        #expect(String(decoding: units, as: UTF16.self).contains("]9;9;"))
        #expect(ShellIntegration.commandLine(#""C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo"#).contains("-EncodedCommand"))
        #expect(ShellIntegration.commandLine("cmd.exe") == #"cmd.exe /k prompt $e]9;9;$P$e\$P$G"#)
    }

    @Test func linesWithTheirOwnCommandRunAsWritten() {
        #expect(ShellIntegration.commandLine("powershell.exe -File build.ps1") == "powershell.exe -File build.ps1")
        #expect(ShellIntegration.commandLine("cmd.exe /k") == "cmd.exe /k")
        #expect(ShellIntegration.commandLine("wsl.exe -d Ubuntu --cd ~") == "wsl.exe -d Ubuntu --cd ~")
    }

    @Test func gitBashAndAWSLShellReportTheirFolderThroughPromptCommand() {
        let bash = ShellIntegration.environment(for: #""C:\Program Files\Git\bin\bash.exe" --login -i"#, merging: ["A": "1"])
        #expect(bash["A"] == "1" && bash["CHERE_INVOKING"] == "1" && bash["PROMPT_COMMAND"]?.contains("cygpath -w") == true)
        let wsl = ShellIntegration.environment(for: "wsl.exe -d Ubuntu --cd ~", merging: ["WSLENV": "USERPROFILE/p"])
        // with the switch off, 0.50.1's pane: only the folder report crosses
        #expect(wsl["PROMPT_COMMAND"]?.contains("wslpath -w") == true && wsl["WSLENV"] == "USERPROFILE/p:PROMPT_COMMAND/u")
        #expect(wsl["AGTERMCTL"] == nil)
    }

    @Test func aWSLShellGetsThePaneAndThisAppsAgtermctl() throws {
        let tool = #"C:\Program Files\agterm\agtermctl.exe"#
        let wsl = ShellIntegration.environment(for: "wsl.exe -d Ubuntu", merging: ["AGTERM_SOCKET": #"C:\s\agterm.sock"#], agtermctl: tool)
        let entries = try #require(wsl["WSLENV"]).split(separator: ":").map(String.init)
        #expect(wsl["AGTERMCTL"] == tool && entries.contains("AGTERMCTL/up"))
        // a Windows path for agtermctl.exe: `/p` would turn it into one only a Linux client reads, which cannot connect
        #expect(entries.contains("AGTERM_SOCKET/u") && entries.contains("AGTERM_SESSION_ID/u") && entries.contains("AGTERM_PANE_ID/u"))
        #expect(ShellIntegration.environment(for: #"C:\Windows\System32\bash.exe ~"#, merging: [:], agtermctl: tool)["AGTERMCTL"] == tool)
        #expect(ShellIntegration.environment(for: "powershell.exe -NoLogo", merging: [:], agtermctl: tool)["AGTERMCTL"] == nil)
    }

    @Test func theUsersOwnWSLENVKeepsItsOtherEntriesAndLosesTheOldAgtermOnes() throws {
        let old = "USERPROFILE/p:AGTERM_SESSION_ID/u:AGTERM_SOCKET/up:agterm_state_dir/up:AGTERMCTL/u"
        let shared = try #require(ShellIntegration.environment(for: "wsl.exe", merging: ["WslEnv": old], agtermctl: "a.exe")["WslEnv"])
        let names = shared.split(separator: ":").map { String($0.prefix { $0 != "/" }).uppercased() }
        #expect(shared.hasPrefix("USERPROFILE/p:") && !shared.contains("AGTERM_SOCKET/up") && !names.contains("AGTERM_STATE_DIR"))
        #expect(names.count == Set(names).count)
    }

    @Test func aGivenProgramOrAnotherShellKeepsItsEnvironment() {
        for line in ["wsl.exe -d Ubuntu -e htop", "wsl.exe -d Ubuntu -- ls", #"C:\Windows\System32\bash.exe -c ls"#, #"C:\Windows\System32\bash.exe"#, "bash.exe -c ls", "cmd.exe",
                     "powershell.exe -NoLogo"] {
            #expect(ShellIntegration.environment(for: line, merging: ["A": "1"]) == ["A": "1"])
        }
    }
}
