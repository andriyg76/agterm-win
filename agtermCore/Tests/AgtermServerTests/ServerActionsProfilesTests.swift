import AgtermLaunchProfiles
import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsProfilesTests {
    private let harness: ServerHarness

    init() throws {
        harness = try ServerHarness()
        harness.actions.profiles = [LaunchProfile(name: "Z shell", commandLine: "/bin/zsh -l"), LaunchProfile(name: "Top", commandLine: "top")]
    }

    private func newSession(profile: String?) async throws -> Session {
        var args = ControlArgs()
        args.profile = profile
        return try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew, args: args)))
    }

    @Test func versionMarksTheProfileThatStartsTheServersShellAsDefault() async {
        let reply = await harness.actions.serve(ControlRequest(cmd: .version))
        #expect(reply.result?.profiles == [ControlLaunchProfile(name: "Z shell", default: true), ControlLaunchProfile(name: "Top")])
    }

    @Test func aNamedProfileRunsAsTheCreationCommandAndReadsBack() async throws {
        let session = try await newSession(profile: "top")
        #expect(session.initialCommand == "top" && session.launchProfile == "Top")
        let node = harness.actions.tree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.profile == "Top")
    }

    @Test(arguments: ["z shell", nil] as [String?])
    func theDefaultProfileRunsTheIntegratedShell(profile: String?) async throws {
        let session = try await newSession(profile: profile)
        #expect(session.initialCommand == nil && session.launchProfile == "Z shell")
        #expect(harness.runner.launches.last?.argv.isEmpty == true)
    }
}
