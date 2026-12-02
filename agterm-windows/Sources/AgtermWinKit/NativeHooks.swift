import Foundation
import agtermCore

/// NativeHooks is agterm-win's `hooks.conf`, as agterm-linux's `LinuxHooks` and a Mac's `HookController` keep it: the
/// parsed file and its diagnostics, and agtermCore's `HookScheduler` running it against every recorded event.
/// A hook line runs under `cmd.exe /d /s /c` where a Mac runs `/bin/sh -c`; the app supplies the launcher.
@MainActor
public final class NativeHooks {
    public let scheduler: HookScheduler
    public private(set) var diagnostics: [KeymapDiagnostic] = []
    public private(set) var path: URL
    // the config directory is a setting Settings can move, so each reload asks for it
    private let configDirectory: () -> URL

    public init(launcher: HookLauncher, configDirectory: @escaping () -> URL) {
        scheduler = HookScheduler(launcher: launcher)
        self.configDirectory = configDirectory
        path = ConfigPaths.hooksPath(configDirectory: configDirectory())
    }

    /// reload reads `<configDirectory>\hooks.conf` and applies it; a missing file means no hooks, an unreadable one is a
    /// diagnostic and no hooks. It returns the diagnostic count, `hooks.reload`'s reply.
    @discardableResult
    public func reload() -> Int {
        path = ConfigPaths.hooksPath(configDirectory: configDirectory())
        do {
            let parsed = parseHooksConf(try String(contentsOf: path, encoding: .utf8))
            diagnostics = parsed.diagnostics
            scheduler.apply(parsed.hooks)
        } catch {
            diagnostics = FileManager.default.fileExists(atPath: path.path)
                ? [KeymapDiagnostic(line: 0, message: "could not read hooks.conf: \(error.localizedDescription)")]
                : []
            scheduler.apply(Hooks())
        }
        return diagnostics.count
    }

    /// list is `hooks.list`'s reply.
    public func list() -> ControlHooks {
        ControlHooks(path: path.path, diagnostics: diagnostics.map { ControlKeymapDiagnostic(line: $0.line, message: $0.message) },
                     hooks: scheduler.status)
    }

    /// ensureStarter writes the commented starter when there is no file, as Edit Hooks… does on a Mac.
    public func ensureStarter() {
        path = ConfigPaths.hooksPath(configDirectory: configDirectory())
        guard !FileManager.default.fileExists(atPath: path.path) else { return }
        try? FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(Self.starter.utf8).write(to: path)
    }

    /// commandLine runs a hook line under cmd.exe: `/d` skips AutoRun, and `/s` with the outer quotes hands the line over
    /// as written, so its own quotes, `&&` and `%VAR%` reach cmd untouched.
    public static func commandLine(_ line: String, comSpec: String?) -> String {
        let shell = comSpec.flatMap { $0.isEmpty ? nil : $0 } ?? "cmd.exe"
        return "\"\(shell)\" /d /s /c \"\(line)\""
    }

    /// environment is what a hook runs with: the app's own, the `AGT_*` set a Mac exports, the state directory so a bare
    /// agtermctl finds this app, and agtermctl's folder first on PATH.
    public static func environment(event: ControlEvent, socket: String, stateDirectory: String, cliDirectory: String?,
                                   base: [String: String]) -> [String: String] {
        var environment = base
        environment["AGT_EVENT_KIND"] = event.kind.rawValue
        environment["AGT_EVENT_STATUS"] = event.payload.status ?? ""
        environment["AGT_EVENT_HOST"] = event.payload.host ?? ""
        environment["AGT_SESSION_ID"] = event.session ?? ""
        environment["AGT_WORKSPACE_ID"] = event.workspace ?? ""
        environment["AGT_WINDOW_ID"] = event.window ?? ""
        environment["AGT_SOCKET"] = socket
        environment["AGTERM_STATE_DIR"] = stateDirectory
        if let cliDirectory {
            let key = environment.keys.first { $0.uppercased() == "PATH" } ?? "Path"
            environment[key] = cliDirectory + ";" + (environment[key] ?? "")
        }
        return environment
    }

    /// starter is the commented `hooks.conf` a first Edit Hooks… writes: agtermCore's starter with cmd.exe in place of
    /// /bin/sh, so every line is a comment and a fresh file runs nothing.
    public static let starter: String = {
        let kinds = ControlEventKind.allCases.map(\.rawValue).joined(separator: ", ")
        return """
        # agterm hooks — run a command line when a control event fires. Edit this file and run
        # File ▸ Settings ▸ Reload Hooks (or `agtermctl hooks reload`) to apply. Blank lines and lines starting
        # with `#` are ignored.
        #
        #   on <kind> <command line...>
        #
        # Kinds: \(kinds).
        # Several lines per kind are allowed and run independently; an identical kind+command line is
        # skipped with a diagnostic. Everything after the kind is the command line, run by `cmd.exe /d /s /c`
        # as written, with no window, in the app's working directory, one process per line at a time.
        # Further events for a busy line queue in order (256 pending, oldest dropped).
        #
        # The command gets the event as one JSON object on stdin, the shape `agtermctl events --json` prints,
        # and these variables: AGT_EVENT_KIND, AGT_EVENT_STATUS, AGT_EVENT_HOST, AGT_SESSION_ID,
        # AGT_WORKSPACE_ID, AGT_WINDOW_ID, AGT_SOCKET; agtermctl is on PATH and finds this app. A hook whose
        # command emits another event of its own kind triggers itself again; the queue bounds concurrency,
        # it does not detect loops. For PowerShell, run it from the line:
        # powershell -NoProfile -ExecutionPolicy Bypass -File <script.ps1>.
        #
        # Examples:
        #
        #   on status           %USERPROFILE%\\.config\\agterm\\hooks\\status.cmd
        #   on session.closed   echo %TIME% closed %AGT_SESSION_ID%>> %USERPROFILE%\\agterm-sessions.log
        #   on tree.changed     powershell -NoProfile -File %USERPROFILE%\\.config\\agterm\\hooks\\sync.ps1
        #
        # Uncomment and edit a line below to start.
        # on status if "%AGT_EVENT_STATUS%"=="blocked" powershell -NoProfile -c "[console]::beep(880,200)"

        """
    }()
}
