import AgtermLaunchProfiles
import Foundation
import Testing
import agtermCore

struct LaunchProfileTests {
    @Test func unixShellsAreTheExistingBashZshFishOncePerProgram() {
        let etcShells = "# /etc/shells\n/bin/sh\n/bin/bash\n/usr/bin/bash\n/bin/dash\n/usr/bin/zsh\n/bin/zsh\n/usr/bin/fish\n"
        let exists: Set = ["/bin/sh", "/bin/bash", "/usr/bin/bash", "/bin/dash", "/usr/bin/zsh", "/bin/zsh"]
        let merged = { (path: String) in path.replacingOccurrences(of: "/usr/bin/", with: "/bin/") }
        let profiles = LaunchProfiles.unixShells(etcShells: etcShells, account: "/usr/bin/zsh", fileExists: exists.contains, resolve: merged)
        #expect(profiles == [LaunchProfile(name: "Bash", commandLine: "/bin/bash -l"), LaunchProfile(name: "Zsh", commandLine: "/usr/bin/zsh -l")])
    }

    @Test func windowsShellsComeFirstThenEachDistribution() {
        let profiles = LaunchProfiles.available(wslDistributions: ["Ubuntu", "Debian"], powerShell7: #"C:\Program Files\PowerShell\7\pwsh.exe"#)
        #expect(profiles.map(\.name) == ["Windows PowerShell", "PowerShell 7", "Command Prompt", "WSL Ubuntu", "WSL Debian"])
        #expect(profiles[1].commandLine == #""C:\Program Files\PowerShell\7\pwsh.exe" -NoLogo"#)
        #expect(profiles[3].commandLine == "wsl.exe -d Ubuntu --cd ~")
    }

    @Test func withoutPowerShell7OrWSLOnlyTheBuiltInShells() {
        #expect(LaunchProfiles.available(wslDistributions: [], powerShell7: nil).map(\.name) == ["Windows PowerShell", "Command Prompt"])
    }

    @Test func dockerDesktopDistributionsAreLeftOut() {
        let names = LaunchProfiles.available(wslDistributions: ["docker-desktop", "docker-desktop-data", "Ubuntu"], powerShell7: nil).map(\.name)
        #expect(names.last == "WSL Ubuntu" && !names.contains { $0.contains("docker") })
        #expect(LaunchProfiles.serverDistributions(["docker-desktop", "Ubuntu", "Debian"]) == ["Ubuntu", "Debian"])
    }

    @Test func wslListIsUTF16OrWithWSLUTF8UTF8() {
        var data = Data([0xFF, 0xFE])
        for unit in "Ubuntu\r\nDebian-12\r\n\r\n".utf16 { data.append(contentsOf: [UInt8(unit & 0xFF), UInt8(unit >> 8)]) }
        #expect(LaunchProfiles.distributions(fromWSLList: data) == ["Ubuntu", "Debian-12"])
        #expect(LaunchProfiles.distributions(fromWSLList: data.dropFirst(2)) == ["Ubuntu", "Debian-12"])
        #expect(LaunchProfiles.distributions(fromWSLList: Data("Ubuntu\r\nDebian-12\r\n".utf8)) == ["Ubuntu", "Debian-12"])
        #expect(LaunchProfiles.distributions(fromWSLList: Data("Убунту\n".utf8)) == ["Убунту"])
        #expect(LaunchProfiles.distributions(fromWSLList: Data()).isEmpty)
    }

    @Test func remotesConfSeededFromAMisreadUTF8ListIsRepairedOnlyWhileUnchanged() throws {
        let listing = Data("Ubuntu\r\ndocker-desktop\r\n".utf8)
        let units = stride(from: 0, to: listing.count, by: 2).map { UInt16(listing[$0]) | UInt16(listing[$0 + 1]) << 8 }
        let misread = String(decoding: units, as: UTF16.self).split(whereSeparator: \.isNewline).map(String.init)
        let seeded = RemotesConf.template(misread.map { RemotesConf.Record(name: $0, kind: .wsl, target: $0) })
        let repaired = try #require(LaunchProfiles.repairedRemotesConf(seeded, wslList: listing))
        #expect(repaired == RemotesConf.template([RemotesConf.Record(name: "Ubuntu", kind: .wsl, target: "Ubuntu")]))
        #expect(LaunchProfiles.repairedRemotesConf(seeded + "\n[work]\n", wslList: listing) == nil)
        #expect(LaunchProfiles.repairedRemotesConf(repaired, wslList: listing) == nil)
    }

    @Test func profilesAreNamedIgnoringCase() {
        let profiles = LaunchProfiles.available(wslDistributions: ["Ubuntu"], powerShell7: nil)
        #expect(LaunchProfiles.named("wsl ubuntu", in: profiles)?.commandLine == "wsl.exe -d Ubuntu --cd ~")
        #expect(LaunchProfiles.named("Bash", in: profiles) == nil)
    }

    @Test func gitBashFollowsCommandPromptAsALoginShell() {
        let profiles = LaunchProfiles.available(wslDistributions: ["Ubuntu"], powerShell7: nil, gitBash: #"C:\Program Files\Git\bin\bash.exe"#)
        #expect(profiles.map(\.name) == ["Windows PowerShell", "Command Prompt", "Git Bash", "WSL Ubuntu"])
        #expect(profiles[2].commandLine == #""C:\Program Files\Git\bin\bash.exe" --login -i"#)
    }

    @Test func theFileReplacesHidesAndAddsProfiles() {
        let detected = LaunchProfiles.available(wslDistributions: ["Ubuntu"], powerShell7: nil)
        let text = "# comment\r\n! also a comment\nwsl ubuntu = wsl.exe -d Ubuntu --cd ~ -- tmux\nCommand Prompt =\n\nMSYS2 UCRT = C:\\msys64\\usr\\bin\\bash.exe --login -i\n"
        let (overrides, diagnostics) = LaunchProfiles.overrides(fromProperties: text)
        #expect(diagnostics.isEmpty)
        let profiles = LaunchProfiles.applying(overrides, to: detected)
        #expect(profiles.map(\.name) == ["Windows PowerShell", "WSL Ubuntu", "MSYS2 UCRT"])
        #expect(profiles[1].commandLine == "wsl.exe -d Ubuntu --cd ~ -- tmux")
        #expect(profiles[2].commandLine == #"C:\msys64\usr\bin\bash.exe --login -i"#)
    }

    @Test func aBadOrRepeatedLineIsDiagnosedAndSkipped() {
        let (overrides, diagnostics) = LaunchProfiles.overrides(fromProperties: "no separator\n= cmd.exe\nA = one\na = two\n")
        #expect(overrides.map(\.name) == ["A"] && overrides.first?.commandLine == "one")
        #expect(diagnostics.map(\.line) == [1, 2, 4])
    }

    @Test func theStarterListsWhatWasDetectedCommentedOut() {
        let template = LaunchProfiles.template(detected: LaunchProfiles.available(wslDistributions: ["Ubuntu"], powerShell7: nil))
        #expect(template.contains("# WSL Ubuntu = wsl.exe -d Ubuntu --cd ~\n"))
        #expect(LaunchProfiles.overrides(fromProperties: template).overrides.isEmpty)
    }

    @Test func aRemoteProfileOpensATerminalOnItsRecord() {
        let (conf, _) = RemotesConf.parse("""
        [remote.work]
        ssh = 'work'
        [remote.Ubuntu]
        wsl = 'Ubuntu'
        [remote.app]
        docker = 'app'
        on = 'work'
        [remote.lab]
        cmd = 'lab {cmd}'
        """)
        let profiles = ["work", "Ubuntu", "app", "lab", "gone"].map { LaunchProfile(name: $0, commandLine: "remote:\($0)") }
            + [LaunchProfile(name: "cmd", commandLine: "cmd.exe")]
        let (resolved, problems) = LaunchProfiles.resolvingRemotes(profiles, conf: conf)
        #expect(resolved.map(\.name) == ["work", "Ubuntu", "app", "cmd"] && problems.count == 2)
        #expect(resolved[0].commandLine == "ssh -t work" && resolved[1].commandLine == "wsl.exe -d Ubuntu")
        #expect(resolved[2].commandLine.hasPrefix("ssh -t work 'docker' 'exec' '-i' -t 'app' ") && resolved[3].commandLine == "cmd.exe")
    }

    @Test func gitBashIsFoundBesideTheGitOnPathBeforeAnInstall() {
        let files: Set = [#"C:\Git\cmd\git.exe"#, #"C:\Git\bin\bash.exe"#, #"C:\Program Files\Git\bin\bash.exe"#]
        let environment = ["PATH": #"C:\Windows;C:\Git\cmd"#, "ProgramFiles": #"C:\Program Files"#]
        #expect(LaunchProfiles.gitBash(environment: environment, fileExists: files.contains) == #"C:\Git\bin\bash.exe"#)
        #expect(LaunchProfiles.gitBash(environment: ["ProgramFiles": #"C:\Program Files"#], fileExists: files.contains)
            == #"C:\Program Files\Git\bin\bash.exe"#)
        #expect(LaunchProfiles.powerShell7(environment: ["PATH": #"C:\Windows"#], fileExists: files.contains) == nil)
    }

    @Test func theProfileRunningAShellIsMatchedByProgramName() {
        let profiles = LaunchProfiles.available(wslDistributions: ["Ubuntu"], powerShell7: #"C:\Program Files\PowerShell\7\pwsh.exe"#)
        #expect(LaunchProfiles.running(#"C:\WINDOWS\system32\cmd.exe"#, in: profiles)?.name == "Command Prompt")
        #expect(LaunchProfiles.running("pwsh", in: profiles)?.name == "PowerShell 7")
        #expect(LaunchProfiles.running("bash.exe", in: profiles) == nil)
    }
}
