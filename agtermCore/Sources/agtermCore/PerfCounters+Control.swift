import Foundation

/// debug.counters (#892) switches a program's performance counters: `target` is start, stop or status (the default).
/// agterm-win and agterm-server each answer it for their own counters.
extension PerfCounters {
    public enum Action: String, Sendable {
        case start, stop, status
    }

    /// control answers one debug.counters request: start leaves counters that are already on as they are; stop answers the
    /// file's path in `text`; status answers `on since …` or `off`.
    public func control(_ request: ControlRequest, side: String, version: String, directory: URL) -> ControlResponse {
        let word = request.target?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        guard let action = word.isEmpty ? .status : Action(rawValue: word) else {
            return ControlResponse(ok: false, error: "debug.counters takes start, stop or status")
        }
        var result = ControlResult()
        switch action {
        case .start:
            let started = start(side: side, version: version, directory: directory)
            result.text = started ? "on" : "already on"
        case .stop:
            guard PerfCounters.on else { return ControlResponse(ok: false, error: "the counters are off") }
            guard let url = stop() else { return ControlResponse(ok: false, error: "could not write the counters' file") }
            result.text = url.path
        case .status:
            let current = status
            result.text = current.since.map { "on since \(ISO8601DateFormatter().string(from: $0))" } ?? "off"
        }
        return ControlResponse(ok: true, result: result)
    }
}
