import agtermCore

/// ServerLog writes the server's diagnostics to standard error.
public enum ServerLog {
    public static func report(_ line: String) {
        HostLog.rotateStandardErrorIfFull()
        StandardError.line("agterm-server: \(line)")
    }
}
