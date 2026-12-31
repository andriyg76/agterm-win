import AgtermWinKit
import Foundation
import NativeShim
import agtermCore

/// agterm-win's performance counters (#892): Help ▸ Start/Stop Performance Counters and the command palette, the
/// `--perf-counters` launch parameter, and `agtermctl debug counters`. Stopping, and quitting while they are on, writes
/// `perf\agterm-win-*.json` in the state directory.
extension NativeApp {
    static let perfCountersArgument = "--perf-counters"

    /// startPerfCountersIfAsked switches the counters on at launch when the command line asks for them.
    static func startPerfCountersIfAsked(_ arguments: [String], version: String, directory: URL) {
        nt_sidebar_observe_paint { nanoseconds in
            PerfCounters.record(.sidebarPaint, nanoseconds: nanoseconds)
            PerfCounters.tally(.sidebarPaints)
        }
        guard arguments.contains(perfCountersArgument) else { return }
        PerfCounters.shared.start(side: "agterm-win", version: version, directory: directory)
        log("performance counters on (\(perfCountersArgument))")
    }

    static func perfCounters(_ request: ControlRequest) -> ControlResponse {
        PerfCounters.shared.control(request, side: "agterm-win", version: version, directory: stateDirectory)
    }

    /// togglePerfCounters is the menu command: on, or off with a notice naming the file.
    static func togglePerfCounters(owner: NativeShell?) {
        if PerfCounters.on {
            let url = PerfCounters.shared.stop()
            let text = url.map { L10n.t("dialog.countersWritten") + "\n\($0.path.replacingOccurrences(of: "/", with: "\\"))" }
                ?? "The performance counters could not be written."
            if let url { log("performance counters written to \(url.path)") } else { log(.warn, "performance counters could not be written") }
            AppDialogs.present(AppDialog.notice(text, caption: L10n.t("dialog.performanceCounters")), owner: owner?.window)
        } else {
            PerfCounters.shared.start(side: "agterm-win", version: version, directory: stateDirectory)
            log("performance counters on")
        }
    }

    /// stopPerfCountersAtExit writes the counters' file when the app quits with them on.
    static func stopPerfCountersAtExit() {
        guard PerfCounters.on else { return }
        if let url = PerfCounters.shared.stop() { log("performance counters written to \(url.path) at exit") }
        else { log(.warn, "performance counters could not be written at exit") }
    }
}
