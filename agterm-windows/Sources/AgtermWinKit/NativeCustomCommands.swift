import Foundation
import agtermCore

/// NativeCustomCommands starts a `keymap.conf` command as a Mac's `CustomCommandRunner` does, with `cmd.exe /d /s /c` in
/// place of `/bin/sh -c`, the shell agterm-win's hooks already run under: `{AGT_X}` expanded, `$AGT_X` exported, and
/// agtermctl's folder first on PATH.
public enum NativeCustomCommands {
    /// failureHudSeconds is how long a failure panel stays up, the Mac's `failureHudSeconds`.
    public static let failureHudSeconds = 10.0

    public struct Launch: Equatable, Sendable {
        public let commandLine: String
        public let environment: [String: String]
        /// directory is where the command starts; nil inherits the app's.
        public let directory: String?
    }

    /// launch is `command` for `context`; `directory` is the session's local working directory, nil with no session.
    /// `openerPath` runs an `open` rule for that clicked file, as agterm-linux's opener launch: the file in `AGT_PATH` and
    /// the shell text verbatim, since the keymap parser refuses `{AGT_` tokens on an `open` line. `openerLine` is the line a
    /// clicked `path:line` named, in `AGT_LINE`, empty when it named none (umputun/agterm#1210).
    public static func launch(_ command: CustomCommand, context: CommandContext, directory: String?, cliDirectory: String?,
                              base: [String: String], openerPath: String? = nil, openerLine: Int? = nil) -> Launch {
        var environment = base.merging(context.environment()) { _, new in new }
        let pathKey = environment.keys.first { $0.uppercased() == "PATH" } ?? "Path"
        if let cliDirectory { environment[pathKey] = cliDirectory + ";" + (environment[pathKey] ?? "") }
        if let openerPath {
            environment["AGT_PATH"] = openerPath
            environment["AGT_LINE"] = openerLine.map(String.init) ?? ""
        }
        let comSpec = environment.first { $0.key.uppercased() == "COMSPEC" }?.value
        let text = openerPath == nil ? context.expand(command.command) : command.command
        return Launch(commandLine: NativeHooks.commandLine(text, comSpec: comSpec), environment: environment,
                      directory: directory.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// refusal is why `command` cannot run without a session, nil when it can: a session-scoped token would expand empty.
    public static func sessionlessRefusal(_ command: CustomCommand) -> String? {
        CommandContext.referencesSessionScopedContext(command.command) ? "\(command.name) needs an active session" : nil
    }

    /// failureHud is the `--error-hud` panel as `session.hud.open` takes it, on `pane` or session-wide when nil.
    public static func failureHud(_ command: CustomCommand, sessionID: String, reason: String, detail: String?,
                                  pane: OverlayPane?) -> ControlRequest {
        ControlRequest(cmd: .sessionHudOpen, target: sessionID,
                       args: ControlArgs(message: CommandFailure.message(name: command.name, reason: reason), detail: detail,
                                         hideAfter: failureHudSeconds, pane: pane.map { $0 == .left ? "left" : "right" },
                                         position: command.errorPosition.rawValue))
    }
}
