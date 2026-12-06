import Foundation
import Testing
@testable import agtermCore

struct RemoteHostProbeTests {
    private func shell(_ text: String) -> RemoteHostProbe.Shell? { RemoteHostProbe.shell(output: Data(text.utf8)) }

    private func platform(_ text: String, _ shell: RemoteHostProbe.Shell) -> RemoteHostProbe.Platform? {
        RemoteHostProbe.platform(output: Data(text.utf8), shell: shell)
    }

    private let docker = RemoteCommands.parse("box = docker exec -i box\n").commands

    @Test func theProbeOutputNamesTheShellFamily() {
        #expect(shell("agterm-probe %OS%\n") == .posix)
        #expect(shell("agterm-probe 'Windows_NT'\r\n") == .cmd)
        #expect(shell("agterm-probe\r\n%OS%\r\n") == .powershell)
        #expect(shell("Welcome to box\nagterm-probe %OS%\n") == .posix)
        #expect(shell("agterm-probe '%OS%'\n") == nil)
        #expect(shell("agterm-probe\n") == nil)
        #expect(shell("'echo' is not recognized as an internal or external command\n") == nil)
        #expect(shell("") == nil)
    }

    @Test func thePlatformLineIsReadInTheShellsSyntax() {
        #expect(platform("Linux x86_64\n", .posix) == .init(shell: .posix, system: "Linux", architecture: "x86_64"))
        #expect(platform("Darwin arm64\n", .posix) == .init(shell: .posix, system: "Darwin", architecture: "arm64"))
        #expect(platform("Windows_NT AMD64 %PROCESSOR_ARCHITEW6432%\r\n", .cmd)
            == .init(shell: .cmd, system: "Windows_NT", architecture: "AMD64"))
        #expect(platform("Windows_NT x86 ARM64\r\n", .cmd) == .init(shell: .cmd, system: "Windows_NT", architecture: "ARM64"))
        #expect(platform("%OS% %PROCESSOR_ARCHITECTURE% %PROCESSOR_ARCHITEW6432%\n", .powershell) == nil)
        #expect(platform("Linux\n", .posix) == nil)
    }

    @Test func aReleaseExistsForLinuxAndWindowsOnTheirArchitectures() {
        let linux = RemoteHostProbe.Platform(shell: .posix, system: "Linux", architecture: "aarch64")
        #expect(RemoteHostProbe.server(for: linux, host: "box") == .linux(architecture: "aarch64"))
        let cmd = RemoteHostProbe.Platform(shell: .cmd, system: "Windows_NT", architecture: "AMD64")
        #expect(RemoteHostProbe.server(for: cmd, host: "box") == .windows(architecture: "x86_64"))
        let powershell = RemoteHostProbe.Platform(shell: .powershell, system: "Windows_NT", architecture: "ARM64")
        #expect(RemoteHostProbe.server(for: powershell, host: "box").target == .windows(architecture: "aarch64"))
        for (system, architecture, shell, phrase) in [
            ("Darwin", "arm64", RemoteHostProbe.Shell.posix, "Live sessions"),
            ("Windows_NT", "x86", .cmd, "AMD64 and ARM64"),
            ("MINGW64_NT-10.0-26200", "x86_64", .posix, "Windows bash"),
            ("Linux", "riscv64", .posix, "built for Linux"),
            ("FreeBSD", "amd64", .posix, "built for Linux"),
        ] {
            let platform = RemoteHostProbe.Platform(shell: shell, system: system, architecture: architecture)
            guard case .unavailable(let reason) = RemoteHostProbe.server(for: platform, host: "box") else {
                Issue.record("\(system) \(architecture) has a release")
                continue
            }
            #expect(reason.contains(phrase))
        }
    }

    @Test func anSshHostGetsOneLineForItsLoginShell() throws {
        let connection = TerminfoInstall.Connection(destination: "me@box", port: 2222)
        let prefix = try TerminfoInstall.sshCommand(connection, ssh: "ssh")
        #expect(try RemoteHostProbe.shellCommands(connection, remotes: .init()) == [prefix + ["echo agterm-probe '%OS%'"]])
        #expect(try RemoteHostProbe.platformCommand(connection, shell: .posix, remotes: .init()) == prefix + ["uname -sm"])
        #expect(try RemoteHostProbe.platformCommand(connection, shell: .cmd, remotes: .init())
            == prefix + ["echo %OS% %PROCESSOR_ARCHITECTURE% %PROCESSOR_ARCHITEW6432%"])
        #expect(try RemoteHostProbe.platformCommand(connection, shell: .powershell, remotes: .init())
            == prefix + [#"cmd /d /c "echo %OS% %PROCESSOR_ARCHITECTURE% %PROCESSOR_ARCHITEW6432%""#])
    }

    @Test func aDefinedRemoteTriesShThenCmdAsPrograms() throws {
        let connection = TerminfoInstall.Connection(destination: "box")
        let prefix = ["docker", "exec", "-i", "box"]
        #expect(try RemoteHostProbe.shellCommands(connection, remotes: docker) == [
            prefix + ["/bin/sh", "-c", "echo agterm-probe '%OS%'"],
            prefix + ["cmd", "/d", "/c", "echo agterm-probe '%OS%'"],
        ])
        #expect(try RemoteHostProbe.platformCommand(connection, shell: .cmd, remotes: docker)
            == prefix + ["cmd", "/d", "/c", "echo %OS% %PROCESSOR_ARCHITECTURE% %PROCESSOR_ARCHITEW6432%"])
        #expect(throws: ServerInstall.Failure.sshOptionsForDefinedRemote("box")) {
            try RemoteHostProbe.shellCommands(TerminfoInstall.Connection(destination: "box", port: 22), remotes: docker)
        }
    }

    @Test func runFallsThroughToCmdForAWindowsContainer() throws {
        var asked: [[String]] = []
        let platform = try RemoteHostProbe.run(TerminfoInstall.Connection(destination: "box"), remotes: docker) { argv in
            asked.append(argv)
            if argv.contains("/bin/sh") { return (false, Data("executable file not found in $PATH\n".utf8)) }
            if argv.last == RemoteHostProbe.shellLine { return (true, Data("agterm-probe 'Windows_NT'\r\n".utf8)) }
            return (true, Data("Windows_NT AMD64 %PROCESSOR_ARCHITEW6432%\r\n".utf8))
        }
        #expect(platform == .init(shell: .cmd, system: "Windows_NT", architecture: "AMD64"))
        #expect(asked.count == 3)
    }

    @Test func runStopsAtTheFirstShellThatAnswers() throws {
        var asked = 0
        let platform = try RemoteHostProbe.run(TerminfoInstall.Connection(destination: "box"), remotes: docker) { argv in
            asked += 1
            return (true, Data((argv.last == RemoteHostProbe.shellLine ? "agterm-probe %OS%\n" : "Linux x86_64\n").utf8))
        }
        #expect(platform.system == "Linux" && asked == 2)
    }

    @Test func runNamesWhatAnUnknownShellPrinted() {
        #expect(throws: RemoteHostProbe.Failure.unknownShell("nope")) {
            try RemoteHostProbe.run(TerminfoInstall.Connection(destination: "box"), remotes: docker) { _ in (false, Data("nope\n".utf8)) }
        }
    }
}
