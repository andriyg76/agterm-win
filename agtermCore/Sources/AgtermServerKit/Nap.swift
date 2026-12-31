import Foundation

/// Nap is a wait on a thread of its own, which `interrupt` cuts short. PaneObserver waits here rather than in
/// `Task.sleep`, which is a libdispatch timer: on Windows libdispatch also runs a once-a-second timer that asks
/// GetThreadWaitChain about every worker of a root queue that holds work at that instant, a call that walks a snapshot
/// of every thread on the machine. A one-second `Task.sleep` fires with that tick, its wake-up job is on a root queue
/// as the tick looks, and an idle agterm-server spent a quarter to a half of a core in that call.
final class Nap: @unchecked Sendable {
    private let condition = NSCondition()
    /// waiter is the wait in progress, its deadline on the monotonic clock (nil for none) as the observer's pacing is
    private var waiter: (deadline: ContinuousClock.Instant?, resume: CheckedContinuation<Void, Never>)?
    private var started = false
    private var ended = false
    /// cut is an interrupt that came with no wait in progress: the caller's hop to `wait` leaves the main actor free, and a
    /// wake in that gap must still end the next wait
    private var cut = false
    private let name: String

    init(name: String) { self.name = name }

    /// wait returns after `duration`, or forever (nil) until `interrupt` or `end`. One caller waits at a time.
    func wait(_ duration: Duration?) async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            condition.lock()
            defer { condition.unlock() }
            guard !ended, !cut else {
                cut = false
                return resume.resume()
            }
            waiter = (duration.map { ContinuousClock.now + $0 }, resume)
            if !started {
                started = true
                let thread = Thread { [self] in run() }
                thread.name = name
                thread.start()
            }
            condition.signal()
        }
    }

    /// interrupt ends the wait in progress now, or the next one at once when none is in progress.
    func interrupt() {
        condition.lock()
        if waiter != nil { waiter?.deadline = .now } else { cut = true }
        condition.signal()
        condition.unlock()
    }

    /// end lets the wait in progress and every later one return at once, and the thread go.
    func end() {
        condition.lock()
        ended = true
        if waiter != nil { waiter?.deadline = .now }
        condition.signal()
        condition.unlock()
    }

    private func run() {
        condition.lock()
        while true {
            guard let current = waiter else {
                if ended { break }
                condition.wait()
                continue
            }
            guard let deadline = current.deadline else {
                condition.wait()
                continue
            }
            let left = deadline - ContinuousClock.now
            if left > .zero {
                // a second at most per wait: the condition's own deadline is on the wall clock, which may move
                let seconds = min(Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18, 1)
                _ = condition.wait(until: Date(timeIntervalSinceNow: seconds))
                continue
            }
            waiter = nil
            condition.unlock()
            current.resume.resume()
            condition.lock()
        }
        condition.unlock()
    }
}
