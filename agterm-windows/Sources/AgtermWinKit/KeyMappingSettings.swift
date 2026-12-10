import Foundation
import agtermCore

/// KeyMappingSettings are Settings ▸ Key Mapping: the folder holding keymap.conf and its neighbours, and the keyboard
/// layout held while agterm has the keyboard, stored as macOS's `AppSettings` fields of the same names.
public struct KeyMappingSettings: Codable, Equatable, Sendable {
    public var configDirectory: String?
    /// terminalInputSource is the held layout's HKL as eight hex digits; nil is Off.
    public var terminalInputSource: String?
    /// inputSourceMode is the raw `InputSourceMode`; nil is Lock.
    public var inputSourceMode: String?

    public init() {}

    public var effectiveInputSourceMode: InputSourceMode { inputSourceMode.flatMap(InputSourceMode.init(rawValue:)) ?? .lock }

    /// directory resolves the folder as macOS does: the chosen one, else `<stateDir>/config` for an isolated state
    /// directory, else `~/.config/agterm`.
    public func directory(stateDir: String?, home: URL) -> URL {
        ConfigPaths.configDirectory(setting: configDirectory, stateDir: stateDir, home: home)
    }

    /// layoutID names a keyboard layout handle as `terminalInputSource` stores it.
    public static func layoutID(_ handle: UInt) -> String { String(format: "%08X", UInt32(truncatingIfNeeded: handle)) }

    /// diagnosticLine is one keymap problem as the tab lists it; a whole-file one (line 0) shows only its message.
    public static func diagnosticLine(_ diagnostic: KeymapDiagnostic) -> String {
        diagnostic.line > 0 ? L10n.t("settings.keyMapping.diagnosticLine", ["line": String(diagnostic.line), "message": diagnostic.message]) : diagnostic.message
    }
}
