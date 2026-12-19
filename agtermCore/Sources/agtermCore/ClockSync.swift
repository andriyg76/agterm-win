import Foundation

/// ClockSync tells whether this host's clock is synchronized. A pairing code's deadline is this host's time, and the
/// phone reads it against its own clock, so a skewed host makes a fresh code read as expired there (#760).
public enum ClockSync {
    /// warning is what a host showing a pairing code says when its clock is not synchronized.
    public static let warning = "this host's clock is not synchronized, so a phone may read the code as expired; sync the clock if it does"

    /// synchronized asks the system: `w32tm /query /status` on Windows, `timedatectl` on Linux. Nil when it cannot tell,
    /// including on a Mac, which keeps its clock synchronized by default.
    public static func synchronized(seconds: Double = 5) -> Bool? {
        if TestHooks.enabled(.unsynchronizedClock) { return false }
        #if os(Windows)
        let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#
        return AgentHooksSetup.output(of: root + #"\System32\w32tm.exe"#, arguments: ["/query", "/status"], seconds: seconds)
            .flatMap(windows)
        #elseif os(Linux)
        let tool = ["/usr/bin/timedatectl", "/bin/timedatectl"].first { FileManager.default.isExecutableFile(atPath: $0) }
        return tool.flatMap {
            AgentHooksSetup.output(of: $0, arguments: ["show", "--property=NTPSynchronized", "--value"], seconds: seconds)
        }.flatMap(linux)
        #else
        return nil
        #endif
    }

    /// windows reads `w32tm /query /status`: the leap indicator, the first line in every display language, is 3 for a
    /// clock that is not synchronized, and the local CMOS clock (reference id `LOCL`, whatever the language) or the
    /// free-running one is no synchronization either.
    static func windows(_ status: String) -> Bool? {
        let lines = status.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if lines.contains(where: { $0.contains("0x4C4F434C") || $0.hasSuffix("Local CMOS Clock") || $0.hasSuffix("Free-running System Clock") }) {
            return false
        }
        guard let leap = lines.first?.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces).first,
              leap.isNumber else { return nil }
        return leap != "3"
    }

    static func linux(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "yes": true
        case "no": false
        default: nil
        }
    }
}
