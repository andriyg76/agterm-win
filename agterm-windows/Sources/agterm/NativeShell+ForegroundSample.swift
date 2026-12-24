import AgtermWinKit
import agtermCore
import Foundation

extension NativeShell {
    /// ForegroundSample is what one session's panes ran at the last pass.
    struct ForegroundSample {
        var main: CommandRestore.PaneForeground?
        var split: CommandRestore.PaneForeground?
    }

    /// refreshForeground samples the panes when a `tree` read finds the last sample older than 2 s, off the main thread,
    /// and waits for it at most 300 ms before answering with the previous one. Reads during a pass share it, and with no
    /// reads nothing runs.
    func refreshForeground() async {
        guard serverName == nil, Date().timeIntervalSince(foregroundSampledAt) > 2 else { return }
        let pass = foregroundPass ?? Task { @MainActor in
            await sampleForeground()
            foregroundSampledAt = Date()
            foregroundPass = nil
        }
        foregroundPass = pass
        // not a task group, which would wait out the pass on leaving
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = ResumeOnce(continuation)
            Task { @MainActor in await pass.value; once.resume() }
            Task { @MainActor in try? await Task.sleep(nanoseconds: 300_000_000); once.resume() }
        }
    }

    private struct PaneProbe: Sendable {
        let session: Foundation.UUID
        let split: Bool
        let shell: UInt32?
        let daemon: String?
    }

    /// sampleForeground takes the panes' shells here and reads the process table off the main thread. A Live pane's shell
    /// is its daemon's child, named by `zmx list`, which runs for a daemon not listed yet or whose leader is gone, and
    /// at most every 30 s while a listed daemon names no leader.
    private func sampleForeground() async {
        let started = Date()
        let probes = locals.flatMap { session -> [PaneProbe] in
            [(false, session.terminal, session.stored.paneIdentity), (true, session.splitTerminal, session.stored.splitPaneIdentity)]
                .compactMap { split, terminal, identity in
                    guard let terminal else { return nil }
                    let daemon = terminal.backedByZmx ? identity.map(ZmxSupport.localDaemonName(for:)) : nil
                    return PaneProbe(session: session.id, split: split, shell: terminal.shellProcessID, daemon: daemon)
                }
        }
        let cached = zmxLeaders
        let listedLongAgo = Date().timeIntervalSince(zmxListedAt) > 30
        let background = ZmxBackground(executablePath: zmxClient.executablePath, socketDirectory: zmxClient.socketDirectory,
                                       runner: NativeShell.runZmxInBackground, log: { log($0) })
        let (samples, leaders, listed) = await Task.detached { () -> ([Foundation.UUID: ForegroundSample], [String: UInt32?], Bool) in
            let snapshot = ForegroundCommand.snapshot()
            let alive = Set(snapshot.map(\.pid))
            var leaders = cached
            let stale = probes.contains { probe in
                guard let daemon = probe.daemon else { return false }
                guard let listed = leaders[daemon] else { return true }
                return listed.map { !alive.contains($0) } ?? listedLongAgo
            }
            let rows = stale ? background.listSessions() : nil
            if let rows {
                // a daemon missing from the listing waits for the 30 s retry like one that names no leader
                leaders = Dictionary(probes.compactMap { probe in probe.daemon.map { ($0, UInt32?.none) } }) { first, _ in first }
                    .merging(rows.map { ($0.name, $0.leaderPID.map(UInt32.init)) }) { _, listed in listed }
            }
            var samples: [Foundation.UUID: ForegroundSample] = [:]
            for probe in probes {
                guard let shell = probe.shell ?? probe.daemon.flatMap({ leaders[$0] ?? nil }) else { continue }
                let pane = ForegroundCommand.pane(shell: shell, in: snapshot)
                if probe.split { samples[probe.session, default: ForegroundSample()].split = pane } else { samples[probe.session, default: ForegroundSample()].main = pane }
            }
            return (samples, leaders, rows != nil)
        }.value
        zmxLeaders = leaders
        if listed { zmxListedAt = Date() }
        foregroundSamples = samples
        foregroundPasses += 1
        log(.debug, "foreground: pass \(foregroundPasses), \(probes.count) panes in \(Int(Date().timeIntervalSince(started) * 1000)) ms\(listed ? ", zmx listed" : "")")
    }
}

/// ResumeOnce is resumed only from main-actor tasks.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}
