import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherProfileTests {
    private func profileArgs(_ name: String, command: String? = nil) -> ControlArgs {
        var args = ControlArgs(command: command)
        args.profile = name
        return args
    }

    private func withProfiles() -> MockControlActions {
        let actions = MockControlActions()
        actions.profiles = [ControlLaunchProfile(name: "Windows PowerShell", default: true), ControlLaunchProfile(name: "WSL Ubuntu")]
        return actions
    }

    @Test func versionCarriesTheHostsProfilesAndOmitsThemWhereThereAreNone() async {
        let actions = withProfiles()
        let listed = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .version))
        #expect(listed?.result?.profiles == actions.profiles)
        let none = await ControlDispatcher(actions: MockControlActions()).dispatch(ControlRequest(cmd: .version))
        #expect(none?.ok == true && none?.result?.profiles == nil)
    }

    @Test func sessionNewPassesTheHostsSpellingOfAProfileMatchedIgnoringCase() async {
        let actions = withProfiles()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionNew, args: profileArgs("wsl ubuntu")))
        #expect(response?.ok == true)
        #expect(actions.calls == [.sessionNew(ControlSessionCreateOptions(window: nil, cwd: nil, workspace: nil, workspaceName: nil,
                                                                          createWorkspace: nil, command: nil, name: nil,
                                                                          profile: "WSL Ubuntu"))])
    }

    @Test(arguments: [
        (true, "fish", nil, "unknown profile: fish (available: Windows PowerShell, WSL Ubuntu)"),
        (true, "WSL Ubuntu", "top", "use either --command or --profile, not both"),
        (false, "WSL Ubuntu", nil, "this host has no launch profiles"),
    ] as [(Bool, String, String?, String)])
    func sessionNewRefusesAProfileTheHostCannotStart(hasProfiles: Bool, profile: String, command: String?, error: String) async {
        let actions = hasProfiles ? withProfiles() : MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionNew,
                                                                                         args: profileArgs(profile, command: command)))
        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }
}
