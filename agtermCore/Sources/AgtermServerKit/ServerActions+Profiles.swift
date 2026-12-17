import AgtermLaunchProfiles
import agtermCore

/// A Windows server offers agterm-win's launch profiles. The one that starts the server's own shell is the default and
/// runs as that integrated shell; any other runs as the pane's creation command, as agterm-win runs a profile.
extension ServerActions {
    /// launchProfiles answers an empty list while a profiles file hides every profile, so the host still reads as one
    /// with profiles to edit.
    public func launchProfiles() -> [ControlLaunchProfile]? {
        let launchable = launchable
        return launchable.isEmpty && profilesFile == nil ? nil : LaunchProfiles.control(launchable, defaultName: defaultProfile?.name)
    }

    public func launchProfilesEditor() -> String? { profilesFile.flatMap { file in
        let native = file.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? file.path
        return panes.shell?.editorLine(native)
    } }

    /// launchable are the detected profiles with `profilesFile` over them.
    var launchable: [LaunchProfile] {
        guard let profilesFile, let text = try? String(contentsOf: profilesFile, encoding: .utf8) else { return profiles }
        return LaunchProfiles.applying(LaunchProfiles.overrides(fromProperties: text).overrides, to: profiles)
    }

    var defaultProfile: LaunchProfile? { LaunchProfiles.running(panes.shellPath, in: launchable) }

    /// creation is what `session.new` runs and the profile it reads back: a named profile, else a command, else the
    /// integrated shell, reported as the default profile.
    func creation(_ options: ControlSessionCreateOptions) -> (command: String?, profile: String?) {
        guard options.command == nil else { return (options.command, nil) }
        guard let name = options.profile, let profile = LaunchProfiles.named(name, in: launchable), profile != defaultProfile else {
            return (nil, defaultProfile?.name)
        }
        return (profile.commandLine, profile.name)
    }
}
