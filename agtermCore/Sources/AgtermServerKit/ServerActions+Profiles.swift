import AgtermLaunchProfiles
import agtermCore

/// A Windows server offers agterm-win's launch profiles. The one that starts the server's own shell is the default and
/// runs as that integrated shell; any other runs as the pane's creation command, as agterm-win runs a profile.
extension ServerActions {
    public func launchProfiles() -> [ControlLaunchProfile]? {
        profiles.isEmpty ? nil : LaunchProfiles.control(profiles, defaultName: defaultProfile?.name)
    }

    var defaultProfile: LaunchProfile? { LaunchProfiles.running(panes.shellPath, in: profiles) }

    /// creation is what `session.new` runs and the profile it reads back: a named profile, else a command, else the
    /// integrated shell, reported as the default profile.
    func creation(_ options: ControlSessionCreateOptions) -> (command: String?, profile: String?) {
        guard options.command == nil else { return (options.command, nil) }
        guard let name = options.profile, let profile = LaunchProfiles.named(name, in: profiles), profile != defaultProfile else {
            return (nil, defaultProfile?.name)
        }
        return (profile.commandLine, profile.name)
    }
}
