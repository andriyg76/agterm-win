import Foundation
import Testing
@testable import agtermCore

/// PerfCounters share one switch per process, so these run one at a time.
@Suite(.serialized)
struct PerfCountersTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("perf-\(UUID().uuidString)", isDirectory: true)
    }

    private func report(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    @Test func bucketsAreLogScaleFromATenthOfAMillisecond() {
        #expect(PerfHistogram.bucket(0) == 0)
        #expect(PerfHistogram.bucket(99_999) == 0)
        #expect(PerfHistogram.bucket(100_000) == 1)
        #expect(PerfHistogram.bucket(124_000) == 1)
        #expect(PerfHistogram.bucket(126_000) == 2)
        #expect(PerfHistogram.bucket(UInt64.max) == PerfHistogram.bucketCount - 1)
        // 60 s still has a bucket of its own below the open-ended one
        #expect(PerfHistogram.bucket(60_000_000_000) < PerfHistogram.bucketCount - 1)
    }

    @Test func percentilesNeverExceedTheLargestDuration() {
        var histogram = PerfHistogram()
        for _ in 0..<98 { histogram.add(1_000_000) }
        histogram.add(20_000_000)
        histogram.add(30_000_000)
        #expect(histogram.count == 100)
        #expect(histogram.max == 30_000_000)
        let p50 = histogram.percentile(0.5)
        #expect(p50 >= 1_000_000 && p50 < 1_300_000)
        #expect(histogram.percentile(0.99) <= 30_000_000)
        #expect(histogram.percentile(0.99) >= 20_000_000)
        #expect(histogram.percentile(1) == 30_000_000)
        #expect(PerfHistogram().percentile(0.5) == 0)
    }

    @Test func childKindsComeFromTheProgramNameAlone() {
        #expect(PerfTally.child("wsl.exe -d Ubuntu -- agtermctl version") == .childWsl)
        #expect(PerfTally.child(#""C:\Program Files\agterm\zmx.exe" attach x"#) == .childZmx)
        #expect(PerfTally.child("/usr/bin/ssh -T host") == .childSsh)
        #expect(PerfTally.child(#"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe -NoLogo"#) == .childShell)
        #expect(PerfTally.child("/bin/sh -c true") == .childShell)
        #expect(PerfTally.child("docker exec -i c sh") == .childDocker)
        #expect(PerfTally.child("notepad.exe secret.txt") == .childOther)
    }

    @Test func offRecordsNothingAndNowIsZero() throws {
        let counters = PerfCounters.shared
        _ = counters.stop()
        #expect(!PerfCounters.on)
        #expect(PerfCounters.now() == 0)
        PerfCounters.record(.paint, since: 1)
        PerfCounters.tally(.keys)
        #expect(counters.snapshot() == nil)
        #expect(counters.stop() == nil)
    }

    @Test func stopWritesKindsCountsAndTimesOnly() throws {
        let counters = PerfCounters.shared
        _ = counters.stop()
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(counters.start(side: "agterm-test", version: "9.9.9", directory: folder, watchMainThread: false))
        let start = PerfCounters.now()
        #expect(start != 0)
        PerfCounters.record(.controlRun, since: start)
        PerfCounters.tally(.bytesRead, 4096)
        PerfCounters.childStarted(#"C:\secret\folder\wsl.exe -d private-host"#)
        PerfCounters.sessionSwitched()
        PerfCounters.painted(since: PerfCounters.now())
        let url = try #require(counters.stop())
        #expect(!PerfCounters.on)
        #expect(url.deletingLastPathComponent().lastPathComponent == "perf")
        #expect(url.lastPathComponent.hasPrefix("agterm-test-"))
        let report = try report(url)
        #expect(report["format"] as? Int == PerfCounters.format)
        #expect(report["side"] as? String == "agterm-test")
        #expect(report["version"] as? String == "9.9.9")
        let durations = try #require(report["durations"] as? [String: Any])
        #expect(Set(durations.keys) == [PerfDuration.controlRun.rawValue, PerfDuration.paint.rawValue, PerfDuration.sessionSwitchToPaint.rawValue])
        let run = try #require(durations[PerfDuration.controlRun.rawValue] as? [String: Any])
        #expect(run["count"] as? Int == 1)
        let totals = try #require(report["totals"] as? [String: Any])
        #expect(totals[PerfTally.bytesRead.rawValue] as? Int == 4096)
        #expect(totals[PerfTally.childWsl.rawValue] as? Int == 1)
        #expect(totals[PerfTally.paints.rawValue] as? Int == 1)
        let timeline = try #require(report["timeline"] as? [String: Any])
        let rows = try #require(timeline["rows"] as? [[Int]])
        #expect(rows.count == 1)
        // the command line it was given never reaches the file
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(!text.contains("secret"))
        #expect(!text.contains("private-host"))
    }

    @Test func startWhileOnKeepsWhatWasCollected() throws {
        let counters = PerfCounters.shared
        _ = counters.stop()
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(counters.start(side: "agterm-test", version: "1", directory: folder, watchMainThread: false))
        PerfCounters.tally(.keys, 3)
        #expect(!counters.start(side: "other", version: "2", directory: folder, watchMainThread: false))
        let url = try #require(counters.stop())
        let report = try report(url)
        #expect(report["side"] as? String == "agterm-test")
        #expect((report["totals"] as? [String: Any])?[PerfTally.keys.rawValue] as? Int == 3)
    }

    @Test func recordingsInTheSameSecondKeepFilesOfTheirOwn() throws {
        let counters = PerfCounters.shared
        _ = counters.stop()
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        var files: [URL] = []
        for _ in 0..<3 {
            counters.start(side: "agterm-test", version: "1", directory: folder, watchMainThread: false)
            files.append(try #require(counters.stop()))
        }
        #expect(Set(files.map(\.path)).count == 3)
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    }

    @Test func controlAnswersStartStatusAndStop() throws {
        let counters = PerfCounters.shared
        _ = counters.stop()
        let folder = directory()
        defer { try? FileManager.default.removeItem(at: folder) }
        func send(_ action: String?) -> ControlResponse {
            counters.control(ControlRequest(cmd: .debugCounters, target: action), side: "agterm-test", version: "1", directory: folder)
        }
        #expect(send(nil).result?.text == "off")
        #expect(send("stop").ok == false)
        #expect(send("start").result?.text == "on")
        #expect(send("START").result?.text == "already on")
        #expect(send("status").result?.text?.hasPrefix("on since ") == true)
        let stopped = send("stop")
        let path = try #require(stopped.result?.text)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(send("bogus").ok == false)
        _ = counters.stop()
    }
}
