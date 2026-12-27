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
        #if os(Windows)
        #expect(reply.result?.kind == "windows")
        #elseif os(Linux)
        #expect(reply.result?.kind == "linux")
        #else
        #expect(reply.result?.kind == "macos")
        #endif
    }

    @Test func aNamedProfileRunsAsTheCreationCommandAndReadsBack() async throws {
        let session = try await newSession(profile: "top")
        #expect(session.initialCommand == "top" && session.launchProfile == "Top")
        let node = harness.actions.tree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.profile == "Top")
    }

    @Test func theProfilesFileIsReadOverTheDetectedOnesOnEveryAsk() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("profiles-\(UUID().uuidString).properties")
        defer { try? FileManager.default.removeItem(at: file) }
        harness.actions.profilesFile = file
        try Data("Top =\nHtop = htop\n".utf8).write(to: file)
        let edited = await harness.actions.serve(ControlRequest(cmd: .version))
        #expect(edited.result?.profiles == [ControlLaunchProfile(name: "Z shell", default: true), ControlLaunchProfile(name: "Htop")])
        #expect(edited.result?.profilesEditor?.contains("'\(file.path)'") == true)
        #expect(try await newSession(profile: "htop").initialCommand == "htop")
        try Data("Z shell =\nTop =\n".utf8).write(to: file)
        #expect(await harness.actions.serve(ControlRequest(cmd: .version)).result?.profiles == [])
    }

    @Test(arguments: ["z shell", nil] as [String?])
    func theDefaultProfileRunsTheIntegratedShell(profile: String?) async throws {
        let session = try await newSession(profile: profile)
        #expect(session.initialCommand == nil && session.launchProfile == "Z shell")
        #expect(harness.runner.launches.last?.argv.isEmpty == true)
    }

    @Test func aListedShellProfileRunsThatShellIntegratedInEveryPaneOfItsSession() async throws {
        let harness = try ServerHarness(shell: "/bin/bash")
        harness.actions.profiles = [LaunchProfile(name: "Bash", commandLine: "/bin/bash -l"), LaunchProfile(name: "Zsh", commandLine: "/bin/zsh -l")]
        var args = ControlArgs()
        args.profile = "zsh"
        let session = try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew, args: args)))
        #expect(session.initialCommand == nil && session.launchProfile == "Zsh")
        #expect(harness.runner.launches.last?.environment["SHELL"] == "/bin/zsh")
        #expect(harness.panes.shellName(of: session) == "zsh")
        let file = URL(fileURLWithPath: harness.scratch.state).appendingPathComponent("profiles.properties")
        try Data("Zsh =\n".utf8).write(to: file)
        harness.actions.profilesFile = file
        #expect(harness.panes.shellName(of: session) == "zsh")
        let copy = try harness.session(harness.actions.duplicateSession(session.id.uuidString, window: nil))
        #expect(copy.launchProfile == "Zsh" && harness.runner.launches.last?.environment["SHELL"] == "/bin/zsh")
    }

    #if os(Linux)
    @Test func anEditedAccountShellLineRunsWhenPicked() async throws {
        let harness = try ServerHarness(shell: "/bin/bash")
        harness.actions.profiles = [LaunchProfile(name: "Bash", commandLine: "/bin/bash -l")]
        let file = URL(fileURLWithPath: harness.scratch.state).appendingPathComponent("profiles.properties")
        try Data("Bash = /bin/bash -c 'echo hello'\n".utf8).write(to: file)
        harness.actions.profilesFile = file
        var args = ControlArgs()
        args.profile = "bash"
        let session = try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew, args: args)))
        #expect(session.initialCommand == "/bin/bash -c 'echo hello'")
    }
    #endif

    @Test func theEditorLineQuotesTheFileForEachShell() {
        #expect(ServerShell.cmd("cmd.exe").editorLine(#"C:\A&B(1)\p.properties"#)
            == #"if defined EDITOR (%EDITOR% C:\A^&B^(1^)\p.properties) else (edit C:\A^&B^(1^)\p.properties)"#)
        #expect(ServerShell.powerShell("pwsh.exe").editorLine(#"C:\o'k$x\p"#)
            == #"if ($env:EDITOR) { Invoke-Expression "$env:EDITOR 'C:\o''k`$x\p'" } else { edit 'C:\o''k$x\p' }"#)
        #expect(ServerShell.fish("/usr/bin/fish").editorLine("/home/o'k/p")
            == #"sh -c '${VISUAL:-${EDITOR:-vim}} "$1"' agterm-edit-profiles '/home/o'\''k/p'"#)
    }
}
