import agtermCore

/// RemoteProfiles are a server's launch profiles as its `version` lists them.
public struct RemoteProfiles: Equatable, Sendable {
    public let names: [String]
    /// serverDefault is the profile the server starts when none is named.
    public let serverDefault: String?
    /// editorCommand edits the server's `profiles.properties` as a new session there; nil from a server predating it.
    public let editorCommand: String?

    /// nil for a reply without profiles: a host that starts only its login shell.
    public init?(_ result: ControlResult?) {
        guard let profiles = result?.profiles else { return nil }
        self.init(names: profiles.map(\.name), serverDefault: profiles.first { $0.default == true }?.name, editorCommand: result?.profilesEditor)
    }

    public init(names: [String], serverDefault: String?, editorCommand: String?) {
        self.names = names
        self.serverDefault = serverDefault
        self.editorCommand = editorCommand
    }

    /// defaultIndex is the chosen default when it is still listed, else the server's.
    public func defaultIndex(chosen: String?) -> Int? {
        let match = { (name: String?) in name.flatMap { name in names.firstIndex { $0.caseInsensitiveCompare(name) == .orderedSame } } }
        return match(chosen) ?? match(serverDefault) ?? (names.isEmpty ? nil : 0)
    }
}
