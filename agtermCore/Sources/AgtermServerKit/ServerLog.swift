import agtermCore

/// ServerLog writes the server's diagnostics to standard error, those of `LogState.level` and above.
public enum ServerLog {
    public static func report(_ line: String, _ level: LogLevel = .warn) {
        guard level <= LogState.level else { return }
        HostLog.rotateStandardErrorIfFull()
        StandardError.line("agterm-server: \(line)")
    }
}
