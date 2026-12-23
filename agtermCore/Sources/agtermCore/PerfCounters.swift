import Foundation

/// PerfDuration is a timed kind the performance counters keep a histogram of (#892). Names say what is timed; none
/// carries a title, command, path, host or terminal text.
public enum PerfDuration: String, CaseIterable, Sendable {
    /// a key written to a pane until the first output read from that pane after it; in a busy pane that output may not
    /// be the key's echo
    case keyToFirstOutput = "key to first output after it"
    /// one batch of a pane's output through the terminal parser
    case parse = "parse output"
    /// one paint of a terminal
    case paint = "paint"
    /// one paint of the drawn sidebar (agterm-win)
    case sidebarPaint = "sidebar paint"
    /// the drawn sidebar's entries laid out and handed to it (agterm-win)
    case sidebarRebuild = "sidebar rebuild"
    /// a session selected until the next terminal paint
    case sessionSwitchToPaint = "session switch to next paint"
    /// the main thread did not run queued work for this long (only stalls over 50 ms are kept)
    case mainThreadStall = "main thread stall"
    /// a control request read until its handler started
    case controlQueued = "control request queued"
    /// a control request's handler
    case controlRun = "control request run"
    /// a control request's reply written to the socket
    case controlReply = "control request reply"
    /// a server window's connect, from its start until it settled
    case connect = "server connect"
    /// a terminal's program started until its first output
    case startToFirstOutput = "pane start to first output"
    /// a catalog snapshot built for its viewers (agterm-server)
    case catalogSnapshot = "catalog snapshot"
    /// one `zmx list` (agterm-server)
    case zmxList = "zmx list"
}

/// PerfTally is a count the performance counters keep a total of and a per-second timeline for.
public enum PerfTally: String, CaseIterable, Sendable {
    case bytesRead = "bytes read"
    case keys
    case paints
    case sidebarPaints = "sidebar paints"
    /// the milliseconds of main thread stalls, in the second each one ended
    case stallMilliseconds = "main thread stall ms"
    case controlRequests = "control requests"
    case zmxListed = "zmx daemons listed"
    case childWsl = "child wsl"
    case childSsh = "child ssh"
    case childDocker = "child docker"
    case childZmx = "child zmx"
    case childAgtermctl = "child agtermctl"
    case childShell = "child shell"
    case childOther = "child other"

    /// child names the tally of a child process started from `commandLine`, by its program's file name alone.
    public static func child(_ commandLine: String) -> PerfTally {
        let trimmed = commandLine.trimmingCharacters(in: .whitespaces)
        let program: Substring
        if trimmed.hasPrefix("\"") {
            program = trimmed.dropFirst().prefix { $0 != "\"" }
        } else {
            program = trimmed.prefix { $0 != " " }
        }
        var name = program.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { $0.lowercased() } ?? ""
        if name.hasSuffix(".exe") { name.removeLast(4) }
        switch name {
        case "wsl": return .childWsl
        case "ssh": return .childSsh
        case "docker": return .childDocker
        case "zmx": return .childZmx
        case "agtermctl": return .childAgtermctl
        case "sh", "bash", "zsh", "fish", "cmd", "powershell", "pwsh", "agterm-sh", "env": return .childShell
        default: return .childOther
        }
    }
}

/// PerfHistogram is a duration histogram of fixed size: log-scale buckets ×1.25 from 0.1 ms, the last open-ended.
public struct PerfHistogram: Sendable, Equatable {
    public static let bucketCount = 64
    static let base = 100_000.0
    static let ratio = 1.25

    public private(set) var buckets = [UInt64](repeating: 0, count: PerfHistogram.bucketCount)
    public private(set) var count: UInt64 = 0
    public private(set) var total: UInt64 = 0
    public private(set) var max: UInt64 = 0

    public init() {}

    /// bucket is the index `nanoseconds` falls in: 0 holds everything under 0.1 ms.
    public static func bucket(_ nanoseconds: UInt64) -> Int {
        guard Double(nanoseconds) >= base else { return 0 }
        let index = Int(log(Double(nanoseconds) / base) / log(ratio)) + 1
        return Swift.min(index, bucketCount - 1)
    }

    /// upperBound is the largest duration bucket `index` holds, in nanoseconds; the last one has none.
    public static func upperBound(_ index: Int) -> Double {
        index >= bucketCount - 1 ? .infinity : base * pow(ratio, Double(index))
    }

    public mutating func add(_ nanoseconds: UInt64) {
        buckets[Self.bucket(nanoseconds)] += 1
        count += 1
        total &+= nanoseconds
        max = Swift.max(max, nanoseconds)
    }

    /// percentile is the upper bound of the bucket holding the `fraction` quantile, never above the largest duration seen.
    public func percentile(_ fraction: Double) -> UInt64 {
        guard count > 0 else { return 0 }
        let rank = UInt64((Double(count) * fraction).rounded(.up))
        var seen: UInt64 = 0
        for (index, value) in buckets.enumerated() {
            seen += value
            if seen >= Swift.max(rank, 1) {
                let bound = Self.upperBound(index)
                return bound.isFinite ? Swift.min(UInt64(bound), max) : max
            }
        }
        return max
    }
}

/// PerfCounters are agterm-win's and agterm-server's performance counters (#892): off by default, switched on by a command
/// or at launch, and written to one JSON file in the state directory when switched off or at exit. While off a recording
/// call costs one flag check. They only record: nothing in the program reads them to decide anything.
public final class PerfCounters: @unchecked Sendable {
    public static let shared = PerfCounters()

    /// on is read without the lock on every hot path; a recording racing a switch is dropped or kept, either is fine.
    public nonisolated(unsafe) private(set) static var on = false

    public static let format = 1
    public static let stallThreshold: UInt64 = 50_000_000
    static let timelineSeconds = 900

    private let lock = NSLock()
    private var side = ""
    private var version = ""
    private var directory: URL?
    private var startedAt = Date()
    private var startedTick: UInt64 = 0
    private var histograms: [PerfHistogram] = []
    private var totals: [UInt64] = []
    private var timeline: [(second: Int, values: [UInt64])] = []
    private var pendingSwitch: UInt64 = 0
    private var watchdog: Thread?

    init() {}

    /// now is a monotonic tick in nanoseconds while the counters are on, 0 while off: a duration started at 0 records nothing.
    @inline(__always)
    public static func now() -> UInt64 { on ? DispatchTime.now().uptimeNanoseconds : 0 }

    /// record adds the time since `start` (from `now()`) to `kind`.
    @inline(__always)
    public static func record(_ kind: PerfDuration, since start: UInt64) {
        guard on, start != 0 else { return }
        shared.add(kind, DispatchTime.now().uptimeNanoseconds &- start)
    }

    /// tally adds `amount` to `kind` and to the current second of the timeline.
    @inline(__always)
    public static func tally(_ kind: PerfTally, _ amount: Int = 1) {
        guard on, amount > 0 else { return }
        shared.count(kind, UInt64(amount))
    }

    /// childStarted counts a child process by its program's kind.
    @inline(__always)
    public static func childStarted(_ commandLine: String) {
        guard on else { return }
        shared.count(PerfTally.child(commandLine), 1)
    }

    /// record adds a duration timed elsewhere, such as in the native shim.
    @inline(__always)
    public static func record(_ kind: PerfDuration, nanoseconds: UInt64) {
        guard on else { return }
        shared.add(kind, nanoseconds)
    }

    /// sessionSwitched marks a session switch; the next `painted()` closes it.
    @inline(__always)
    public static func sessionSwitched() {
        guard on else { return }
        shared.lock.withLock { shared.pendingSwitch = DispatchTime.now().uptimeNanoseconds }
    }

    /// painted records one paint that started at `start`, closing a pending session switch.
    @inline(__always)
    public static func painted(since start: UInt64) {
        guard on, start != 0 else { return }
        let end = DispatchTime.now().uptimeNanoseconds
        shared.lock.withLock {
            shared.addLocked(.paint, end &- start)
            shared.countLocked(.paints, 1, at: end)
            if shared.pendingSwitch != 0 {
                shared.addLocked(.sessionSwitchToPaint, end &- shared.pendingSwitch)
                shared.pendingSwitch = 0
            }
        }
    }

    public struct Status: Sendable, Equatable {
        public var on: Bool
        public var side: String
        public var since: Date?
    }

    public var status: Status {
        lock.withLock { Status(on: Self.on, side: side, since: Self.on ? startedAt : nil) }
    }

    /// start switches the counters on for `side` (agterm-win, agterm-server), their file going to `directory`/perf; false
    /// when they are already on, which changes and clears nothing. `watchMainThread` times the main queue's stalls.
    @discardableResult
    public func start(side: String, version: String, directory: URL, watchMainThread: Bool = true) -> Bool {
        let started: Bool = lock.withLock {
            guard !Self.on else { return false }
            self.side = side
            self.version = version
            self.directory = directory
            startedAt = Date()
            startedTick = DispatchTime.now().uptimeNanoseconds
            histograms = Array(repeating: PerfHistogram(), count: PerfDuration.allCases.count)
            totals = Array(repeating: 0, count: PerfTally.allCases.count)
            timeline = []
            pendingSwitch = 0
            Self.on = true
            return true
        }
        if started, watchMainThread { startWatchdog() }
        return started
    }

    /// stop switches the counters off and writes what they collected; the file's URL, nil when they were off or it could
    /// not be written.
    @discardableResult
    public func stop() -> URL? {
        let report: (Data, URL)? = lock.withLock {
            guard Self.on, let directory else { return nil }
            Self.on = false
            watchdog?.cancel()
            watchdog = nil
            let stopped = Date()
            let folder = directory.appendingPathComponent("perf", isDirectory: true)
            return (reportLocked(stopped: stopped), folder.appendingPathComponent("\(side)-\(Self.stamp(startedAt))"))
        }
        guard let (data, base) = report else { return nil }
        do {
            try FileManager.default.createDirectory(at: base.deletingLastPathComponent(), withIntermediateDirectories: true)
            // a recording started in the same second as an earlier one gets a name of its own rather than replacing it
            var url = base.appendingPathExtension("json")
            var copy = 2
            while FileManager.default.fileExists(atPath: url.path) {
                url = base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent)-\(copy).json")
                copy += 1
            }
            try data.write(to: url, options: .withoutOverwriting)
            return url
        } catch {
            return nil
        }
    }

    /// snapshot is the report the counters would write now, nil while off.
    public func snapshot() -> Data? {
        lock.withLock { Self.on ? reportLocked(stopped: Date()) : nil }
    }

    // MARK: recording

    private func add(_ kind: PerfDuration, _ nanoseconds: UInt64) {
        lock.withLock { addLocked(kind, nanoseconds) }
    }

    private func count(_ kind: PerfTally, _ amount: UInt64) {
        let tick = DispatchTime.now().uptimeNanoseconds
        lock.withLock { countLocked(kind, amount, at: tick) }
    }

    private func addLocked(_ kind: PerfDuration, _ nanoseconds: UInt64) {
        guard Self.on, let index = PerfDuration.allCases.firstIndex(of: kind) else { return }
        histograms[index].add(nanoseconds)
    }

    private func countLocked(_ kind: PerfTally, _ amount: UInt64, at tick: UInt64) {
        guard Self.on, let index = PerfTally.allCases.firstIndex(of: kind) else { return }
        totals[index] &+= amount
        let second = Int((tick &- startedTick) / 1_000_000_000)
        if timeline.last?.second != second {
            timeline.append((second, Array(repeating: 0, count: PerfTally.allCases.count)))
            pruneTimelineLocked(now: second)
        }
        timeline[timeline.count - 1].values[index] &+= amount
    }

    /// pruneTimelineLocked keeps the rows of the last `timelineSeconds` seconds, however few of them had counts.
    private func pruneTimelineLocked(now second: Int) {
        let oldest = second - Self.timelineSeconds + 1
        if let keep = timeline.firstIndex(where: { $0.second >= oldest }) {
            if keep > 0 { timeline.removeFirst(keep) }
        } else {
            timeline.removeAll()
        }
    }

    /// startWatchdog posts a heartbeat to the main queue every 25 ms while the counters are on and records each one that
    /// waited over the stall threshold. The thread ends with the counters.
    private func startWatchdog() {
        let thread = Thread { [weak self] in
            while let self, PerfCounters.on, Thread.current.isCancelled == false {
                let posted = DispatchTime.now().uptimeNanoseconds
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    let waited = DispatchTime.now().uptimeNanoseconds &- posted
                    if waited > PerfCounters.stallThreshold {
                        self.add(.mainThreadStall, waited)
                        self.count(.stallMilliseconds, waited / 1_000_000)
                    }
                    answered.signal()
                }
                // a stalled main thread holds this one too, so a stall is timed once, when the main thread comes back
                while answered.wait(timeout: .now() + 1) == .timedOut {
                    if !PerfCounters.on || Thread.current.isCancelled { return }
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
        thread.name = "agterm perf watchdog"
        lock.withLock { watchdog = thread }
        thread.start()
    }

    // MARK: report

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    private static func milliseconds(_ nanoseconds: UInt64) -> Double {
        (Double(nanoseconds) / 1_000).rounded() / 1_000
    }

    private static var system: String {
        #if os(Windows)
        "windows"
        #elseif os(macOS)
        "macos"
        #else
        "linux"
        #endif
    }

    private func reportLocked(stopped: Date) -> Data {
        pruneTimelineLocked(now: Int((DispatchTime.now().uptimeNanoseconds &- startedTick) / 1_000_000_000))
        let iso = ISO8601DateFormatter()
        var durations: [String: Any] = [:]
        for (index, kind) in PerfDuration.allCases.enumerated() where histograms[index].count > 0 {
            let histogram = histograms[index]
            let buckets: [[Any]] = histogram.buckets.enumerated().compactMap { bucket, value in
                guard value > 0 else { return nil }
                let bound = PerfHistogram.upperBound(bucket)
                return [bound.isFinite ? (bound / 1_000).rounded() / 1_000 : -1, value]
            }
            durations[kind.rawValue] = [
                "count": histogram.count,
                "totalMs": Self.milliseconds(histogram.total),
                "maxMs": Self.milliseconds(histogram.max),
                "p50Ms": Self.milliseconds(histogram.percentile(0.5)),
                "p95Ms": Self.milliseconds(histogram.percentile(0.95)),
                "p99Ms": Self.milliseconds(histogram.percentile(0.99)),
                "bucketsMs": buckets,
            ] as [String: Any]
        }
        var totalsReport: [String: UInt64] = [:]
        for (index, kind) in PerfTally.allCases.enumerated() where totals[index] > 0 { totalsReport[kind.rawValue] = totals[index] }
        let report: [String: Any] = [
            "format": Self.format,
            "side": side,
            "os": Self.system,
            "version": version,
            "started": iso.string(from: startedAt),
            "stopped": iso.string(from: stopped),
            "seconds": Int(stopped.timeIntervalSince(startedAt).rounded()),
            "durations": durations,
            "totals": totalsReport,
            "timeline": [
                "columns": ["second"] + PerfTally.allCases.map(\.rawValue),
                "rows": timeline.map { [$0.second] + $0.values.map { Int($0) } },
            ] as [String: Any],
        ]
        return (try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
