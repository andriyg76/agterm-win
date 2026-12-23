import Foundation

/// LogLevel is how much agterm-win.log and agterm-server's log hold: the lines of a level and the ones above it. `warn`, the default, keeps
/// problems only; `debug` adds what the program did, `trace` what repeats many times a second, and `off` writes nothing.
public enum LogLevel: String, Codable, CaseIterable, Comparable, Sendable {
    case off, error, warn, debug, trace

    public static let environmentKey = "AGTERM_LOG_LEVEL"
    public static let flag = "--log-level"

    public static func < (one: LogLevel, other: LogLevel) -> Bool { one.rank < other.rank }

    private var rank: Int { Self.allCases.firstIndex(of: self)! }

    /// outcome is the level of a line that says how something went.
    public static func outcome(_ ok: Bool) -> LogLevel { ok ? .debug : .warn }

    /// named reads a level as a user writes it; nil for anything else.
    public static func named(_ text: String) -> LogLevel? { LogLevel(rawValue: text.trimmingCharacters(in: .whitespaces).lowercased()) }

    /// starting is the level a launch logs at: `--log-level`, else `AGTERM_LOG_LEVEL`, else native.json's
    /// `general.logLevel`, else `warn`. A value none of them knows is passed over.
    public static func starting(arguments: [String], environment: [String: String], settings: Data?) -> LogLevel {
        struct Settings: Decodable {
            struct General: Decodable { var logLevel: String? }
            var general: General?
        }
        // what follows `--` is the program a command window runs
        let own = arguments.prefix { $0 != "--" }
        let argument = own.firstIndex(of: flag).flatMap { $0 + 1 < own.count ? own[$0 + 1] : nil }
        let saved = settings.flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }?.general?.logLevel
        return [argument, environment[environmentKey], saved].lazy.compactMap { $0.flatMap(named) }.first ?? .warn
    }
}

/// LogState is the level this program logs at now: `LogLevel.starting`'s, set as it starts, then what `log.level` picks.
public enum LogState {
    private static let current = Locked(LogLevel.warn)

    public static var level: LogLevel {
        get { current.withLock { $0 } }
        set { current.withLock { $0 = newValue } }
    }

    /// answer serves `log.level`: `target` names the new level, which holds until this program restarts; with none it only
    /// reads. The reply's `text` is the level in effect.
    public static func answer(_ request: ControlRequest) -> ControlResponse {
        if let name = request.target {
            guard let level = LogLevel.named(name) else {
                return ControlResponse(ok: false, error: "no log level \(name); use \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            self.level = level
        }
        return ControlResponse(ok: true, result: ControlResult(text: level.rawValue))
    }
}
