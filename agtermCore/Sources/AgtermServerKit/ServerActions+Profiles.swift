import AgtermLaunchProfiles
import agtermCore
#if os(Windows)
import WinSDK
#endif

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
        #if os(Windows)
        return panes.shell?.editorLine(Self.shortName(native))
        #else
        return Self.unixEditorLine(native, template: LaunchProfiles.unixTemplate(detected: profiles))
        #endif
    } }

    /// unixEditorLine edits `path` as a creation command, so the login shell has set `VISUAL` and `EDITOR` as in any new
    /// session: `$VISUAL`, else `$EDITOR`, else the first of nano, vim and vi; a missing file is written as `template` first.
    static func unixEditorLine(_ path: String, template: String) -> String {
        let script = #"f=$1; if [ ! -e "$f" ]; then mkdir -p "$(dirname "$f")" && printf '%s' "$2" > "$f"; fi; "#
            + #"e=${VISUAL:-$EDITOR}; if [ -z "$e" ]; then for c in nano vim vi; do "#
            + #"if command -v "$c" >/dev/null 2>&1; then e=$c; break; fi; done; fi; "#
            + #"if [ -z "$e" ]; then echo "agterm: no editor found; set EDITOR" >&2; exit 1; fi; exec $e "$f""#
        let quote = { (word: String) in "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        return "sh -c " + quote(script) + " agterm-edit-profiles " + quote(path) + " " + quote(template)
    }

    /// integratedShell is the shell a profile starts as an integrated login shell: one the server listed (Bash, Zsh,
    /// Fish) with the command it listed; a profile the file gives another command runs that command instead.
    func integratedShell(profile name: String?) -> ServerShell? {
        guard let name, let profile = LaunchProfiles.named(name, in: launchable), profiles.contains(profile) else { return nil }
        return Self.listedShell(profile)
    }

    /// sessionShell is the listed shell a session started integrated, read from the detected shells so that editing or
    /// hiding its profile afterwards leaves the open session's panes alone.
    func sessionShell(_ session: Session) -> ServerShell? {
        guard session.initialCommand == nil, let name = session.launchProfile,
              let profile = LaunchProfiles.named(name, in: profiles) else { return nil }
        return Self.listedShell(profile)
    }

    /// editedOnLinux tells a Linux server's account shell given another line in the file, which runs that line; a
    /// Windows server keeps starting its own shell for the default profile.
    static func editedOnLinux(_ profile: LaunchProfile, detected: [LaunchProfile]) -> Bool {
        #if os(Linux)
        !detected.contains(profile)
        #else
        false
        #endif
    }

    private static func listedShell(_ profile: LaunchProfile) -> ServerShell? {
        guard LaunchProfiles.unixShellNames.values.contains(profile.name), profile.commandLine.hasSuffix(" -l") else { return nil }
        return ServerShell.named(String(profile.commandLine.dropLast(3)))
    }

    /// shortName is `path`'s 8.3 form, which has no spaces for cmd to split on; the path itself where the volume has none.
    static func shortName(_ path: String) -> String {
        #if os(Windows)
        path.withCString(encodedAs: UTF16.self) { wide in
            var buffer = [UInt16](repeating: 0, count: Int(MAX_PATH) * 2)
            let count = GetShortPathNameW(wide, &buffer, DWORD(buffer.count))
            return count > 0 && Int(count) < buffer.count ? String(decoding: buffer.prefix(Int(count)), as: UTF16.self) : path
        }
        #else
        path
        #endif
    }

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
        guard let name = options.profile, let profile = LaunchProfiles.named(name, in: launchable),
              profile != defaultProfile || Self.editedOnLinux(profile, detected: profiles) else {
            return (nil, defaultProfile?.name)
        }
        return integratedShell(profile: profile.name) == nil ? (profile.commandLine, profile.name) : (nil, profile.name)
    }
}
