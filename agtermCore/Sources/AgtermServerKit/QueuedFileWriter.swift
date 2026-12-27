import Foundation
import agtermCore

/// QueuedFileWriter writes the server's state files on a serial queue of its own, so the fsync an atomic write does
/// on Linux (100 ms to over a second on a busy disk) never holds the main actor. Writes land in the order they were
/// made, across files, as they did when each was written at once: the catalog before the pending-close journal that
/// relies on it. A write that comes while the newest queued one is of the same file replaces it, so a turn that saves
/// a file twice writes it once. A read prefers the newest queued content (`pending`) to the file. A failed write is
/// reported once and marks its file failed until a later write of it lands; the next save writes the newest state.
final class QueuedFileWriter: AtomicFileWriter, @unchecked Sendable {
    /// Ticket collects the newest write a served command made, through `QueuedFileWriter.ticket`, so its reply waits
    /// for its own writes and not for those other work made meanwhile.
    final class Ticket: @unchecked Sendable {
        fileprivate(set) var through = 0
    }

    @TaskLocal static var ticket: Ticket?

    private struct Entry {
        let url: URL
        var data: Data
        /// generation is the count of writes made when this one was, raised when a later write replaces its data.
        var generation: Int
        /// unlessFailed skips this write when the last finished write of that file failed.
        let unlessFailed: URL?
    }

    private let condition = NSCondition()
    private var entries: [Entry] = []
    /// inFlight is the entry being written, which `pending` still serves.
    private var inFlight: Entry?
    /// generation counts the writes made; finished is the generation of the last write that finished, in order.
    private(set) var generation = 0
    private var finished = 0
    private var failures: Set<URL> = []
    /// unwritten holds the content of a file's last failed write until a later write of it lands, so a store that
    /// reads before it saves (Recent Closed) does not drop what the failed write carried.
    private var unwritten: [URL: Data] = [:]
    /// closed drops every write: a stopping server that gave up waiting writes nothing past its state lock.
    private var closed = false
    private var running = false
    /// waiters are the `settled` calls waiting for the write count they named.
    private var waiters: [(target: Int, resume: CheckedContinuation<Void, Never>)] = []
    private let queue = DispatchQueue(label: "agterm-server.state-writes", qos: .utility)
    private let put: @Sendable (Data, URL) throws -> Void
    private let report: @Sendable (String) -> Void

    init(put: @escaping @Sendable (Data, URL) throws -> Void = { try $0.writeAtomically(to: $1) },
         report: @escaping @Sendable (String) -> Void = { ServerLog.report($0) }) {
        self.put = put
        self.report = report
    }

    func write(_ data: Data, to url: URL) throws {
        enqueue(data, to: url, unlessFailed: nil)
    }

    /// write queues `data` for `url`, to be skipped and counted as failed if the last finished write of `other`
    /// failed by the time it is due: the pending-close journal is never written over a catalog that did not land.
    func write(_ data: Data, to url: URL, unlessFailed other: URL) {
        enqueue(data, to: url, unlessFailed: other)
    }

    private func enqueue(_ data: Data, to url: URL, unlessFailed: URL?) {
        condition.lock()
        defer { condition.unlock() }
        guard !closed else { return }
        generation += 1
        Self.ticket?.through = generation
        if let last = entries.indices.last, entries[last].url == url, entries[last].unlessFailed == unlessFailed {
            entries[last].data = data
            entries[last].generation = generation
        } else {
            entries.append(Entry(url: url, data: data, generation: generation, unlessFailed: unlessFailed))
        }
        guard !running else { return }
        running = true
        queue.async { [self] in drain() }
    }

    func pending(_ url: URL) -> Data? {
        condition.lock()
        defer { condition.unlock() }
        return entries.last { $0.url == url }?.data ?? (inFlight?.url == url ? inFlight?.data : nil) ?? unwritten[url]
    }

    func flush(_ url: URL) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let target = generation
        while finished < target { condition.wait() }
        return !failures.contains(url)
    }

    func failed(_ url: URL) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return failures.contains(url)
    }

    /// writes is the generation now, read under the lock, for `settled(through:)`.
    var writes: Int {
        condition.lock()
        defer { condition.unlock() }
        return generation
    }

    /// settled returns once every write up to generation `target` is done, suspending rather than blocking: a
    /// command's reply waits for the state files it changed without holding the main actor.
    func settled(through target: Int) async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            condition.lock()
            if finished >= target {
                condition.unlock()
                resume.resume()
                return
            }
            waiters.append((target, resume))
            condition.unlock()
        }
    }

    /// drain waits up to `timeout` for every queued write, for a server that is stopping; false when some were
    /// still queued or being written then.
    @discardableResult
    func drain(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        condition.lock()
        defer { condition.unlock() }
        let target = generation
        while finished < target {
            guard condition.wait(until: deadline) else { return finished >= target }
        }
        return true
    }

    /// close drops the queued writes and every later one; a write already under way still finishes.
    func close() {
        condition.lock()
        closed = true
        entries.removeAll()
        // nothing will finish them: what they waited for is not coming
        finished = generation
        let ready = waiters
        waiters.removeAll()
        condition.broadcast()
        condition.unlock()
        ready.forEach { $0.resume.resume() }
    }

    private func drain() {
        while true {
            condition.lock()
            guard !entries.isEmpty else {
                running = false
                condition.unlock()
                return
            }
            let entry = entries.removeFirst()
            inFlight = entry
            let skip = entry.unlessFailed.map(failures.contains) ?? false
            condition.unlock()
            var error: Error?
            if !skip {
                do { try put(entry.data, entry.url) } catch let failure { error = failure }
            }
            // reported before it counts as finished, so a flush that sees the failure also finds it reported
            if let error { report("could not save \(entry.url.lastPathComponent): \(error)") }
            condition.lock()
            inFlight = nil
            if skip || error != nil {
                failures.insert(entry.url)
                if !skip { unwritten[entry.url] = entry.data }
            } else {
                failures.remove(entry.url)
                unwritten[entry.url] = nil
            }
            finished = max(finished, entry.generation)
            let ready = waiters.filter { $0.target <= finished }
            waiters.removeAll { $0.target <= finished }
            condition.broadcast()
            condition.unlock()
            ready.forEach { $0.resume.resume() }
        }
    }
}
