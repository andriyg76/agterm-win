/// agterm-win's control commands and `session.new --profile`.
extension ControlDispatcher {
    /// launchProfile resolves `session.new --profile` to the host's spelling, matched ignoring case: a host that starts only
    /// its login shell would drop the unknown field, so the name is checked here rather than left to start a shell nobody
    /// asked for.
    func launchProfile(named name: String, command: String?) -> Result<String, ProfileRejection> {
        if command != nil { return .failure(ProfileRejection("use either --command or --profile, not both")) }
        guard let profiles = actions.launchProfiles() else { return .failure(ProfileRejection("this host has no launch profiles")) }
        guard let match = profiles.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
            let available = profiles.map(\.name).joined(separator: ", ")
            return .failure(ProfileRejection("unknown profile: \(name) (available: \(available))"))
        }
        return .success(match.name)
    }

    func dispatchDialogStyle(_ request: ControlRequest) -> ControlResponse {
        guard let mode = ControlDialogStyleMode.parse(request.args?.mode) else {
            return ControlResponse(ok: false, error: "invalid dialog style: \(request.args?.mode ?? "toggle")")
        }
        return actions.setDialogStyle(mode)
    }

    func dispatchAppIcon(_ request: ControlRequest) -> ControlResponse {
        guard let color = AppIconColor(rawValue: request.args?.mode ?? "") else {
            return ControlResponse(ok: false, error: "invalid app icon: \(request.args?.mode ?? "")")
        }
        return actions.setAppIcon(color)
    }

    func dispatchWindowTint(_ request: ControlRequest) async -> ControlResponse {
        switch Self.tintUpdate(request.args, command: request.cmd.rawValue) {
        case .failure(let rejection): ControlResponse(ok: false, error: rejection.message)
        case .success(let update): await actions.setWindowTint(request.target, update: update)
        }
    }

    /// withLaunchProfiles adds the host's launch profiles to a `version` reply.
    func withLaunchProfiles(_ identity: ControlResponse) -> ControlResponse {
        guard identity.ok, let profiles = actions.launchProfiles() else { return identity }
        var response = identity
        var result = response.result ?? ControlResult()
        result.profiles = profiles
        result.profilesEditor = actions.launchProfilesEditor()
        response.result = result
        return response
    }
}

struct ProfileRejection: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
