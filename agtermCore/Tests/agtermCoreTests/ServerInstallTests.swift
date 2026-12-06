import Foundation
import Testing
@testable import agtermCore

struct ServerInstallTests {
    private let digest = String(repeating: "ab", count: 32)

    @Test func theAssetAndItsURLFollowTheReleaseNaming() {
        #expect(ServerInstall.assetName(version: "1.2.3", architecture: "x86_64") == "agterm-server-1.2.3-linux-x86_64.tar.gz")
        #expect(ServerInstall.downloadURL(version: "1.2.3", architecture: "aarch64").absoluteString
            == "https://github.com/umputun/agterm/releases/download/v1.2.3/agterm-server-1.2.3-linux-aarch64.tar.gz")
        #expect(ServerInstall.downloadURL(version: "0.44.1013", architecture: "x86_64", repository: "andriyg76/agterm-win").absoluteString
            == "https://github.com/andriyg76/agterm-win/releases/download/v0.44.1013/agterm-server-0.44.1013-linux-x86_64.tar.gz")
    }

    @Test func aWindowsHostTakesTheZipFromTheSameRelease() {
        let target = ServerInstall.Target.windows(architecture: "aarch64")
        #expect(ServerInstall.assetName(version: "0.45.6-agw", target: target) == "agterm-server-0.45.6-agw-windows-aarch64.zip")
        #expect(ServerInstall.downloadURL(version: "0.45.6-agw", target: target, repository: "andriyg76/agterm-win").absoluteString
            == "https://github.com/andriyg76/agterm-win/releases/download/v0.45.6/agterm-server-0.45.6-agw-windows-aarch64.zip")
    }

    @Test func aWindowsHostGetsQuoteFreeCmdLinesInItsShell() throws {
        let windows = ServerInstall.Target.windows(architecture: "x86_64")
        let connection = TerminfoInstall.Connection(destination: "me@winbox")
        let prefix = try TerminfoInstall.sshCommand(connection, ssh: "ssh")
        let unpack = ServerInstall.windowsUnpackLine
        let installer = ServerInstall.windowsInstallerLine
        #expect(!unpack.contains("\"") && !installer.contains("\"") && !unpack.contains("'") && !installer.contains("'"))
        #expect(try ServerInstall.unpackCommand(connection, target: windows, shell: .cmd, remotes: .init()) == prefix + [unpack])
        #expect(try ServerInstall.installerCommand(connection, target: windows, shell: .powershell, remotes: .init())
            == prefix + ["cmd /d /c '\(installer)'"])
        let docker = RemoteCommands.parse("winbox = docker exec -i winbox\n").commands
        #expect(try ServerInstall.unpackCommand(TerminfoInstall.Connection(destination: "winbox"), target: windows, shell: .cmd, remotes: docker)
            == ["docker", "exec", "-i", "winbox", "cmd", "/d", "/c", unpack])
        let linux = ServerInstall.Target.linux(architecture: "x86_64")
        #expect(try ServerInstall.installerCommand(connection, target: linux, shell: .posix, remotes: .init())
            == ServerInstall.installerCommand(connection, remotes: .init()))
    }

    @Test func theStartRunsTheInstalledServerInTheProbedShell() throws {
        let connection = TerminfoInstall.Connection(destination: "me@box")
        let prefix = try TerminfoInstall.sshCommand(connection, ssh: "ssh")
        #expect(try ServerInstall.startCommand(connection, target: .linux(architecture: "x86_64"), shell: .posix, remotes: .init())
            == prefix + [ServerInstall.installerCommand + " --start"])
        for line in [ServerInstall.windowsStartLine, ServerInstall.windowsTerminalStartLine] {
            #expect(!line.contains("\"") && !line.contains("'"))
        }
        #expect(try ServerInstall.startCommand(connection, target: .windows(architecture: "x86_64"), shell: .cmd, remotes: .init())
            == prefix + [ServerInstall.windowsStartLine])
        #expect(try ServerInstall.terminalStartCommand(connection, shell: .powershell, remotes: .init())
            == prefix + ["cmd /d /c '\(ServerInstall.windowsTerminalStartLine)'"])
    }

    @Test func aWindowsHostIsAskedForTheVersionOfTheServerInItsOwnStateDirectory() throws {
        let windows = ServerInstall.Target.windows(architecture: "x86_64")
        let line = ServerInstall.windowsVersionLine
        #expect(!line.contains("\"") && !line.contains("'") && line.contains(#"agterm-server&& "#))
        #expect(try ServerInstall.versionCommand(TerminfoInstall.Connection(destination: "me@winbox"), target: windows, shell: .powershell,
                                                 remotes: .init()).last == "cmd /d /c '\(line)'")
        let docker = RemoteCommands.parse("winbox = docker exec -i winbox\n").commands
        #expect(try ServerInstall.versionCommand(TerminfoInstall.Connection(destination: "winbox"), target: windows, shell: .cmd, remotes: docker)
            == ["docker", "exec", "-i", "winbox", "cmd", "/d", "/c", line])
    }

    @Test func anAgtermWinServerDownloadsFromTheReleaseThatCarriesIt() {
        #expect(ServerInstall.downloadURL(version: "0.44.1015-agw", architecture: "x86_64", repository: "andriyg76/agterm-win").absoluteString
            == "https://github.com/andriyg76/agterm-win/releases/download/v0.44.1015/agterm-server-0.44.1015-agw-linux-x86_64.tar.gz")
        #expect(ServerInstall.downloadURL(version: "0.44.0-agw.2", architecture: "aarch64", repository: "andriyg76/agterm-win").absoluteString
            == "https://github.com/andriyg76/agterm-win/releases/download/server-v0.44.0-agw.2/agterm-server-0.44.0-agw.2-linux-aarch64.tar.gz")
        #expect(ServerInstall.downloadURL(version: "0.45.6-agw.pre3", architecture: "x86_64", repository: "andriyg76/agterm-win").absoluteString
            == "https://github.com/andriyg76/agterm-win/releases/download/server-v0.45.6-agw.pre3/agterm-server-0.45.6-agw.pre3-linux-x86_64.tar.gz")
        #expect(ServerInstall.Release("andriyg76/agterm-win 0.44.0-agw.2")?.version == "0.44.0-agw.2")
        #expect(ServerInstall.Release("andriyg76/agterm-win 0.45.6-agw.pre3")?.version == "0.45.6-agw.pre3")
        #expect(ServerInstall.Release("andriyg76/agterm-win 0.44.1015-agw")?.version == "0.44.1015-agw")
    }

    @Test func aServerReleaseLineNamesItsRepositoryAndVersion() {
        #expect(ServerInstall.Release("andriyg76/agterm-win 0.44.1013\n") == ServerInstall.Release("andriyg76/agterm-win  0.44.1013"))
        #expect(ServerInstall.Release("umputun/agterm 0.44.1")?.repository == "umputun/agterm")
        #expect(ServerInstall.Release("umputun/agterm 0.44.1")?.version == "0.44.1")
    }

    @Test(arguments: ["0.44.1", "umputun 0.44.1", "umputun/agterm v0.44.1", "umputun/agterm 0.44", "a/b 1.2.3 extra", "",
                      "a/b 1.2.3-agw.", "a/b 1.2.3-win", "a/b 1.2.3-agw.1x", "a/b 1.2.3-agw.pre", "a/b 1.2.3-agw.rc1"])
    func anyOtherServerReleaseLineIsRefused(_ text: String) {
        #expect(ServerInstall.Release(text) == nil)
    }

    @Test(arguments: ["aarch64\n", "x86_64", "  x86_64 \r\n"])
    func aSupportedArchitectureIsRead(_ output: String) throws {
        #expect(ServerInstall.architectures.contains(try ServerInstall.architecture(probeOutput: Data(output.utf8))))
    }

    @Test(arguments: ["riscv64\n", "", "arm64", "x86_64\nextra"])
    func anyOtherProbeOutputIsRefused(_ output: String) {
        #expect(throws: ServerInstall.Failure.self) { try ServerInstall.architecture(probeOutput: Data(output.utf8)) }
    }

    @Test func theChecksumLineForTheAssetIsReturnedLowercase() throws {
        let other = String(repeating: "cd", count: 32)
        let text = "\(other)  agterm-server-1.2.3-linux-aarch64.tar.gz\n\(digest.uppercased())  agterm-server-1.2.3-linux-x86_64.tar.gz\n"

        #expect(try ServerInstall.checksum(for: "agterm-server-1.2.3-linux-x86_64.tar.gz", in: text) == digest)
    }

    @Test func aMissingEntryIsAnError() {
        #expect(throws: ServerInstall.Failure.checksumMissing(asset: "b.tar.gz")) {
            try ServerInstall.checksum(for: "b.tar.gz", in: "\(digest)  a.tar.gz\n")
        }
    }

    @Test func aDuplicateEntryIsAnError() {
        #expect(throws: ServerInstall.Failure.checksumDuplicate(asset: "a.tar.gz")) {
            try ServerInstall.checksum(for: "a.tar.gz", in: "\(digest)  a.tar.gz\n\(digest)  a.tar.gz\n")
        }
    }

    @Test(arguments: [
        "abc  a.tar.gz\n",
        "\(String(repeating: "zz", count: 32))  a.tar.gz\n",
        "\(String(repeating: "ab", count: 32)) a.tar.gz\n",
        "\(String(repeating: "ab", count: 32))\n",
    ])
    func aMalformedLineIsAnErrorEvenBesideAGoodOne(_ bad: String) {
        #expect(throws: ServerInstall.Failure.self) {
            try ServerInstall.checksum(for: "a.tar.gz", in: "\(digest)  a.tar.gz\n" + bad)
        }
    }

    @Test func everySshPhaseSharesTerminfosConnectionPrefix() throws {
        let connection = TerminfoInstall.Connection(destination: "me@box", port: 2222, identities: ["/k"], jump: "bastion", config: "/cfg")
        let prefix = try TerminfoInstall.sshCommand(connection, ssh: "ssh")

        #expect(try ServerInstall.probeCommand(connection) == prefix + ["uname -m"])
        #expect(try ServerInstall.unpackCommand(connection) == prefix + ["sh -c '\(ServerInstall.unpackScript)'"])
        #expect(try ServerInstall.installerCommand(connection) == prefix + [#"bash "$HOME/.local/lib/agterm-server/install.sh""#])
        #expect(prefix.contains("StdinNull=no") && !prefix.contains("BatchMode=yes"))
    }

    @Test func anOptionLookingDestinationIsRefused() {
        #expect(throws: TerminfoInstall.Failure.invalidDestination) {
            try ServerInstall.probeCommand(TerminfoInstall.Connection(destination: "-oProxyCommand=x"))
        }
    }

    @Test func theRemoteStringsAreTheOnesTheDeveloperScriptSends() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/install-server.sh")
        let text = try String(contentsOf: script, encoding: .utf8)

        #expect(text.contains("unpack='\(ServerInstall.unpackScript)'\n"))
        #expect(text.contains("'\(ServerInstall.installerCommand)'"))
        #expect(!ServerInstall.unpackScript.contains("'") && !ServerInstall.unpackScript.contains("\n"))
    }

    #if os(macOS)
    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/tcsh"])
    func theUnpackSwapsInTheTarballUnderEveryLoginShell(_ shell: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("server-unpack-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = try #require(ServerInstall.unpackCommand(TerminfoInstall.Connection(destination: "box")).last)

        for (name, body) in [("old", "first"), ("install.sh", "second")] {
            let stage = root.appendingPathComponent("stage-\(name)")
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: stage.appendingPathComponent(name))
            let tarball = root.appendingPathComponent("\(name).tar.gz")
            #expect(try Self.exec("/usr/bin/tar", ["-C", stage.path, "-czf", tarball.path, "."], stdin: nil, home: home) == 0)
            #expect(try Self.exec(shell, ["-c", remote], stdin: tarball, home: home) == 0)
        }

        let lib = home.appendingPathComponent(".local/lib")
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.path) == ["agterm-server"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.appendingPathComponent("agterm-server").path) == ["install.sh"])
    }

    private static func exec(_ executable: String, _ arguments: [String], stdin: URL?, home: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        if let stdin { process.standardInput = try FileHandle(forReadingFrom: stdin) }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    #endif

    @Test(arguments: [(ForegroundSpawn.Outcome.exited(0), Int32(0)), (.exited(3), 3), (.exited(4), 4), (.exited(1), 1), (.exited(255), 1), (.signaled(9), 1)])
    func theInstallerOutcomeMapsToTheCommandsExitCode(_ outcome: ForegroundSpawn.Outcome, _ code: Int32) {
        #expect(ServerInstall.exitCode(outcome) == code)
    }

    @Test func aFailedInstallerIsNamedByItsLastLine() {
        let output = "wrote unit\r\nFailed to connect to user scope bus via local transport: No such file or directory\n\n"
        #expect(ServerInstall.installerFailure(destination: "Ubuntu-26.04", status: 1, output: output)
            == "the installer on Ubuntu-26.04 exited 1: Failed to connect to user scope bus via local transport: No such file or directory")
        #expect(ServerInstall.installerFailure(destination: "Ubuntu", status: 1, output: " \n") == "the installer on Ubuntu exited 1")
    }

    @Test func consoleTextReturnsEveryBareLineFeedToTheFirstColumnAcrossChunks() {
        var previous: UInt8?
        #expect(ServerInstall.consoleText(Data("a\nb\r\nc\r".utf8), previous: &previous) == Data("a\r\nb\r\nc\r".utf8))
        #expect(ServerInstall.consoleText(Data("\nd\n".utf8), previous: &previous) == Data("\nd\r\n".utf8))
    }
}
