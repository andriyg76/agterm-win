import ArgumentParser
import agtermCore

extension Keymap.Check {
    /// diagnostics are what `keymap list` shows for `text`; agterm-win adds its own rules to the parser's.
    static func diagnostics(_ text: String, windowsRules: Bool = isWindowsBuild) -> [KeymapDiagnostic] {
        let (keymap, diagnostics) = parseKeymap(text)
        return windowsRules ? diagnostics + WindowsKeymapRules.diagnostics(for: keymap) : diagnostics
    }

    #if os(Windows)
    static let isWindowsBuild = true
    #else
    static let isWindowsBuild = false
    #endif
}

extension Theme.Set {
    static func onOff(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "on": true
        case "off": false
        default: nil
        }
    }
}

// MARK: - server updates

/// `agtermctl server updates [MODE]` on agterm-win: no mode reads the setting. App-wide, so no `--window`.
struct ServerUpdates: RequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "updates",
        abstract: "Set or read what agterm-win does with a remote's agterm-server of another version (ask|replace|older).",
        discussion: "ask asks before replacing it; replace installs this agterm-win's server whenever the versions differ; "
            + "older replaces only a server with the same suffix and a lower x.y.z and keeps any other. With no MODE the "
            + "current one is printed."
    )
    @Argument(help: "Mode: ask, replace or older. Omit to read the current mode.") var mode: String?
    @OptionGroup var options: BasicOptions

    func validate() throws {
        guard let mode else { return }
        guard ServerUpdatePolicy(rawValue: mode) != nil else { throw ValidationError("mode must be ask, replace or older") }
    }

    func makeRequest() throws -> ControlRequest {
        ControlRequest(cmd: .serverUpdates, args: mode.map { ControlArgs(mode: $0) })
    }
}
