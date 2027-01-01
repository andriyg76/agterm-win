import Foundation
import agtermCore

/// PaneObserver keeps the catalog in step with the daemons behind it, as a Mac's surfaces report their own exits:
/// every tick reads one `zmx list` and applies it.
@MainActor
final class PaneObserver {
    static let interval: Duration = .seconds(1)

    /// pacing is the wait after a listing before the next one, nil for none until `wake`. It is read after each
    /// listing and again at `repace`, which whatever shortens it calls (#894).
    var pacing: @MainActor () -> Duration? = { PaneObserver.interval }
    /// nap is where the loop waits for the next listing: on a thread of its own, not a dispatch timer (see Nap)
    private var nap = Nap(name: "agterm pane observer")
    private var woken = false
    private var failed = false

    let store: AppStore
    let panes: ServerPanes
    let cwd: (Int32) -> String?
    /// observe reads, for a capture, the process holding the terminal of the shell with the given pid.
    let observe: (_ leader: Int32, _ shell: String?) -> RestartReplay.Observation
    /// captureInterval spaces the captures an ended session's restart replays, counted between listings' `listedAt`.
    var captureInterval: TimeInterval = 10
    private var capturedAt: Date?
    /// bootTime is when the host booted: an exit record older than it was written as the host shut down, by a shell
    /// that ended with its daemon, so its pane was lost rather than exited. Nil reads every record as an exit.
    let bootTime: Date?
    private var stopped = false
    /// onRespawn hears that a parent's pane runs a fresh shell under the same daemon name.
    var onRespawn: ((_ session: UUID, _ daemon: String) -> Void)?
    /// onApplied runs after each listing is settled, which is when pane lifecycle and cwd change.
    var onApplied: (() -> Void)?
    private var loop: Task<Void, Never>?
    /// running is the listing in flight and queued the one that begins after it, both shared by every caller
    private var running: (id: Int, task: Task<Void, Never>)?
    private var queued: (id: Int, task: Task<Void, Never>)?
    private var listings = 0

    init(store: AppStore, panes: ServerPanes, cwd: @escaping (Int32) -> String? = ProcCwd.foreground,
         observe: @escaping (_ leader: Int32, _ shell: String?) -> RestartReplay.Observation = ProcReplay.observation,
         bootTime: Date? = ProcBoot.time()) {
        self.store = store
        self.panes = panes
        self.cwd = cwd
        self.observe = observe
        self.bootTime = bootTime
    }

    /// start lists until `stop`, each listing when `wait` says it is due.
    func start() {
        guard loop == nil else { return }
        stopped = false
        // a stopped observer's nap was ended for good
        nap = Nap(name: "agterm pane observer")
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.listing()
                let listed = ContinuousClock.now
                while !Task.isCancelled {
                    guard let self else { return }
                    let wait = self.wait(since: listed, now: ContinuousClock.now)
                    if wait == .zero { break }
                    await self.nap.wait(wait)
                }
            }
        }
    }

    /// wake asks for a listing a second after the last one at the latest, whatever `pacing` says: a client came or
    /// asked. Listings stay a second apart however many requests come, since each is a zmx.exe start on Windows.
    func wake() {
        woken = true
        nap.interrupt()
    }

    /// repace reads `pacing` again now, for a change that shortens it without a request, such as a viewer adopted.
    func repace() { nap.interrupt() }

    /// wait is how long after `now` the listing taken at `listed` is due again: zero when it is due, which consumes a
    /// `wake`, and nil for not until a `wake`.
    func wait(since listed: ContinuousClock.Instant, now: ContinuousClock.Instant) -> Duration? {
        let elapsed = now - listed
        // a failed listing is retried a second later, or a start's survivors would wait for the next request
        if woken || failed {
            guard elapsed >= Self.interval else { return Self.interval - elapsed }
            woken = false
            return .zero
        }
        guard let pace = pacing() else { return nil }
        return elapsed >= pace ? .zero : pace - elapsed
    }

    /// listing returns once a listing that began after the call is applied or failed. Callers meanwhile share it,
    /// and listings never overlap, so an older one is never applied over a newer one.
    func listing() async {
        if let queued { return await queued.task.value }
        listings += 1
        let id = listings, before = running?.task
        // a subscriber waits on it, so it does not queue behind the rest of the pool's work
        let task = Task(priority: .high) { [weak self] in
            await before?.value
            guard let self else { return }
            if queued?.id == id { (running, queued) = (queued, nil) }
            await tick()
            if running?.id == id { running = nil }
        }
        if before == nil { running = (id, task) } else { queued = (id, task) }
        await task.value
    }

    /// tick lists the daemons off the main actor, since that waits on zmx, and applies the listing; a listing that
    /// failed changes nothing.
    func tick() async {
        let runner = panes.runner
        let began = Date()
        let listing = PerfCounters.now()
        let result = await Task.detached(priority: Task.currentPriority, operation: { try? runner.list() }).value
        guard !stopped else { return }
        failed = result == nil
        guard let records = result else { return }
        PerfCounters.record(.zmxList, since: listing)
        PerfCounters.tally(.zmxListed, records.count)
        panes.listing = (records, began)
        apply(records, listedAt: began)
    }

    /// stop ends the ticks, a listing still in flight included, so a server stopping with the host settles nothing.
    func stop() {
        stopped = true
        loop?.cancel()
        loop = nil
        nap.end()
    }

    /// apply settles one complete listing taken at `listedAt`. First every listed pane is marked daemon-backed, which
    /// is how a restarted server adopts its survivors; then every missing pane leaves the set at once, and only
    /// then is each session settled, so a promotion never picks a pane that is gone too. A pane started after the
    /// listing began is skipped: it cannot be in it.
    func apply(_ records: [ZmxSessionRecord], listedAt: Date) {
        let records = panes.endUnownedScratches(records)
        let listed = Dictionary(records.map { ($0.name, $0) }) { first, _ in first }
        var missing: [(session: Session, identities: [UUID])] = []
        // a page row has no daemon, so its absence from a listing never ends it
        for session in store.workspaces.flatMap(\.sessions) where !session.ended && session.content == .terminal {
            var gone: [UUID] = []
            for (identity, role) in panesOf(session) {
                if let record = listed[panes.zmxName(for: identity)] {
                    session.daemonBackedPanes.insert(identity)
                    updateCwd(of: session, role: role, leader: record.leaderPID)
                } else if !panes.started(identity, since: listedAt), !panes.isRestarting(identity) {
                    gone.append(identity)
                }
            }
            if !gone.isEmpty { missing.append((session, gone)) }
        }
        for (session, gone) in missing { gone.forEach { session.daemonBackedPanes.remove($0) } }
        for (session, gone) in missing { settle(session, gone: gone) }
        settleScratches(listed, listedAt: listedAt)
        store.settleRestoredCompletions { pane in
            guard let record = listed[panes.zmxName(for: pane)] else { return .absent }
            guard record.clients != nil, let shell = record.leaderPID.flatMap({ panes.daemonShell($0) }) else { return .unknown }
            return .running(leader: shell)
        }
        captureIfDue(records, listedAt: listedAt)
        onApplied?()
    }

    /// captureIfDue records each listed pane's foreground program, saving when one changed, at most once per interval.
    private func captureIfDue(_ records: [ZmxSessionRecord], listedAt: Date) {
        if let capturedAt, listedAt.timeIntervalSince(capturedAt) < captureInterval { return }
        capturedAt = listedAt
        let leaders = Dictionary(records.compactMap { record in record.leaderPID.map { (record.name, $0) } }) { first, _ in first }
        if ServerRestore.captureAll(store: store, panes: panes, leaders: leaders, observe: observe).changed { store.save() }
    }

    /// settleScratches refreshes the directory of every session's listed scratch, an ended session's included, and
    /// clears one whose daemon a listing no longer holds: its shell exited or its daemon was lost.
    private func settleScratches(_ listed: [String: ZmxSessionRecord], listedAt: Date) {
        for session in store.workspaces.flatMap(\.sessions) {
            guard let scratch = session.scratchDaemon else { continue }
            if let record = listed[ZmxSupport.hostDaemonName(ZmxSupport.scratchDaemonName(for: scratch.identity))] {
                updateCwd(of: session, role: .scratch, leader: record.leaderPID)
                continue
            }
            guard !panes.started(scratch.identity, since: listedAt) else { continue }
            _ = consumeExitRecord(scratch.identity)
            panes.forgetScratch(scratch.identity)
            store.dropScratchDaemon(session.id)
        }
    }

    private func panesOf(_ session: Session) -> [(UUID, StatusPane)] {
        var result = [(session.paneIdentity, StatusPane.left)]
        if session.hasSplit, let split = session.splitPaneIdentity { result.append((split, .right)) }
        return result
    }

    /// settle ends the panes whose daemons are gone: a shell that exited closes its pane as the Mac's exit does,
    /// promoting a live split or respawning a parent; a lost daemon ends that pane alone, and a session left with no
    /// live pane after a loss stays as ended.
    private func settle(_ session: Session, gone: [UUID]) {
        let exited = gone.filter(consumeExitRecord)
        let primaryGone = gone.contains(session.paneIdentity)
        let live = panesOf(session).map(\.0).filter(session.daemonBackedPanes.contains)
        if live.isEmpty {
            guard exited.count == gone.count else {
                store.markSessionEnded(session.id)
                return
            }
            guard store.closePrimaryPane(session.id, alreadyFinalized: session.paneIdentity) == .respawned else { return }
            let workspace = store.sessionLocation(ofSession: session.id)?.workspace
            guard panes.start(.init(identity: session.paneIdentity, session: session, workspace: workspace, pane: .left,
                                    directory: session.effectiveCwd)) == nil else {
                store.markSessionEnded(session.id)
                return
            }
            onRespawn?(session.id, ZmxSupport.daemonName(for: session.paneIdentity))
            return
        }
        if primaryGone {
            _ = store.closePrimaryPane(session.id, alreadyFinalized: session.paneIdentity)
        } else if let split = session.splitPaneIdentity, gone.contains(split) {
            store.closeSplitPane(session.id, alreadyFinalized: split)
        }
    }

    /// settleExited runs the exit transition of a pane whose daemon a confirmed kill ended. zmx writes no exit record
    /// for a killed daemon, so one is written here and the pane settles as if its shell had exited.
    func settleExited(_ session: Session, identity: UUID) {
        _ = FileManager.default.createFile(atPath: panes.exitRecord(identity), contents: nil)
        session.daemonBackedPanes.remove(identity)
        settle(session, gone: [identity])
        onApplied?()
    }

    /// consumeExitRecord reports whether `identity`'s shell exited, removing the record it read; a record from before
    /// the host booted is removed and answers no.
    private func consumeExitRecord(_ identity: UUID) -> Bool {
        let path = panes.exitRecord(identity)
        guard let written = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return false }
        try? FileManager.default.removeItem(atPath: path)
        return bootTime.map { written >= $0 } ?? true
    }

    private func updateCwd(of session: Session, role: StatusPane, leader: Int32?) {
        guard let leader, let directory = cwd(leader) else { return }
        switch role {
        case .left: if session.currentCwd != directory { session.currentCwd = directory }
        case .right: if session.splitCwd != directory { session.splitCwd = directory }
        case .scratch: if session.scratchCwd != directory { session.scratchCwd = directory }
        }
    }
}

/// ProcCwd reads a pane's working directory with no terminal to report it: the directory of the process in the
/// foreground of the shell's terminal, from `/proc`. Linux only; elsewhere there is none.
enum ProcCwd {
    static func foreground(leader: Int32) -> String? {
        #if os(Linux)
        let group = foregroundGroup(of: leader) ?? leader
        return link("/proc/\(group > 0 ? group : leader)/cwd") ?? link("/proc/\(leader)/cwd")
        #else
        return nil
        #endif
    }

    /// folders are where the shell `leader` and the running programs of its terminal's foreground job work, parents before
    /// their children.
    static func folders(leader: Int32) -> (shell: String?, programs: [String]) {
        #if os(Linux)
        let shell = link("/proc/\(leader)/cwd")
        guard let group = foregroundGroup(of: leader), group != leader,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return (shell, []) }
        let job = entries.compactMap { entry -> (pid: Int32, parent: Int32)? in
            guard let pid = Int32(entry), let stat = ProcFile.text(atPath: "/proc/\(pid)/stat"), let close = stat.lastIndex(of: ")") else { return nil }
            // after the name: state, ppid, pgrp
            let fields = stat[stat.index(after: close)...].split(separator: " ")
            guard fields.count > 2, Int32(fields[2]) == group, let parent = Int32(fields[1]) else { return nil }
            return (pid, parent)
        }
        return (shell, FileTreeReader.parentsFirst(job).compactMap { link("/proc/\($0)/cwd") })
        #else
        return (nil, [])
        #endif
    }

    /// foregroundGroup is field 8 of `/proc/<pid>/stat`, the terminal's foreground process group; the fields are
    /// counted after the command name's closing parenthesis, since the name itself may hold spaces.
    static func foregroundGroup(of pid: Int32) -> Int32? {
        guard let stat = ProcFile.text(atPath: "/proc/\(pid)/stat") else { return nil }
        return parseForegroundGroup(stat)
    }

    static func parseForegroundGroup(_ stat: String) -> Int32? {
        guard let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        // after the name: state, ppid, pgrp, session, tty_nr, tpgid
        guard fields.count > 5, let group = Int32(fields[5]), group > 0 else { return nil }
        return group
    }

    #if os(Linux)
    private static func link(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
    #endif
}

/// ProcForeground reads the argv of the program in the foreground of a pane's terminal from `/proc`, the shell
/// itself while it waits at a prompt. Linux only; elsewhere there is none.
enum ProcForeground {
    static func argv(leader: Int32) -> [String]? {
        #if os(Linux)
        let group = ProcCwd.foregroundGroup(of: leader) ?? leader
        guard let data = ProcFile.data(atPath: "/proc/\(group)/cmdline") else { return nil }
        return parseCmdline(data)
        #elseif os(Windows)
        return WindowsForeground.argv(leader: leader)
        #else
        return nil
        #endif
    }

    /// parseCmdline splits `/proc/<pid>/cmdline`, whose arguments each end in a NUL; nil for an empty one, which a
    /// kernel thread or a process already gone reports.
    static func parseCmdline(_ data: Data) -> [String]? {
        var parts = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if parts.last == "" { parts.removeLast() }
        return parts.isEmpty ? nil : parts
    }
}
