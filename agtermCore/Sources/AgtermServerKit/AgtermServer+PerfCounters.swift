import Foundation
import agtermCore
#if os(Windows)
import WinSDK
#endif

/// agterm-server's performance counters (#892): `debug.counters` on its socket, or AGTERM_PERF_COUNTERS=1 at start, which
/// is taken out of the environment so the panes' programs do not inherit it. The file goes to the state directory's perf
/// folder when they are switched off or the server stops (SIGTERM, SIGINT, a Windows console stop); a killed server writes none.
extension AgtermServer {
    public static let perfCountersVariable = "AGTERM_PERF_COUNTERS"

    var perfCountersDirectory: URL { URL(fileURLWithPath: configuration.stateDirectory, isDirectory: true) }

    func perfCounters(_ request: ControlRequest) -> ControlResponse {
        PerfCounters.shared.control(request, side: "agterm-server", version: ServerVersion.current, directory: perfCountersDirectory)
    }

    /// takePerfCountersVariable says whether the variable asks for counters, and drops it from this process's environment.
    public static func takePerfCountersVariable() -> Bool {
        let value = ProcessInfo.processInfo.environment[perfCountersVariable]
        #if os(Windows)
        SetEnvironmentVariableW(Array(perfCountersVariable.utf16) + [0], nil)
        #else
        unsetenv(perfCountersVariable)
        #endif
        return value.map { ["1", "true", "on", "yes"].contains($0.lowercased()) } ?? false
    }

    public func startPerfCounters() {
        PerfCounters.shared.start(side: "agterm-server", version: ServerVersion.current, directory: perfCountersDirectory)
        ServerLog.report("performance counters on", .debug)
    }

    func stopPerfCounters() {
        guard PerfCounters.on else { return }
        if let url = PerfCounters.shared.stop() { ServerLog.report("performance counters written to \(url.path)", .debug) }
        else { ServerLog.report("performance counters could not be written") }
    }
}
