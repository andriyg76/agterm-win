import Foundation
import Testing
@testable import agtermCore

struct RemoteHostProbeTests {
    private let docker = RemoteCommands.parse("box = docker exec -i box\n").commands

    @Test func thePlatformIsTheLastLinePrinted() {
        #expect(RemoteHostProbe.platform(output: Data("Welcome to box\nLinux x86_64\n".utf8))
            == .init(system: "Linux", architecture: "x86_64"))
        #expect(RemoteHostProbe.platform(output: Data("Linux\n".utf8)) == nil)
    }

    @Test func onlyLinuxOnItsArchitecturesTakesARelease() {
        #expect(RemoteHostProbe.server(for: .init(system: "Linux", architecture: "aarch64"), host: "box") == .linux(architecture: "aarch64"))
        for platform in [RemoteHostProbe.Platform(system: "Darwin", architecture: "arm64"), .init(system: "Linux", architecture: "riscv64"),
                         .init(system: "MINGW64_NT-10.0-26200", architecture: "x86_64")] {
            #expect(RemoteHostProbe.server(for: platform, host: "box").architecture == nil)
        }
    }

    @Test func aDefinedRemoteRunsTheProbeUnderShAndTakesNoSshOptions() throws {
        #expect(try RemoteHostProbe.platformCommand(TerminfoInstall.Connection(destination: "box"), remotes: docker)
            == ["docker", "exec", "-i", "box", "/bin/sh", "-c", "uname -sm"])
        #expect(throws: ServerInstall.Failure.sshOptionsForDefinedRemote("box")) {
            try RemoteHostProbe.platformCommand(TerminfoInstall.Connection(destination: "box", port: 22), remotes: docker)
        }
    }
}
