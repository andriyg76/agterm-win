import Foundation
import agtermCore

/// PageServeProcessTransport carries a page channel over a page-serve helper's pipes for the core's `PageServeClient`,
/// whose requests interleave as `ReplicaPageServeClient`'s cannot: a review's replica sends edits while its page reads.
final class PageServeProcessTransport: PageServeTransport, @unchecked Sendable {
    private let process: HiddenProcess
    private let lock = NSLock()
    private var closed = false
    private let gate = PageLineGate(64)

    init(_ process: HiddenProcess) { self.process = process }

    @MainActor
    static func start(host: RemoteHost, token: String) throws -> PageServeProcessTransport {
        PageServeProcessTransport(try host.start(try RemoteSession.pageServeCommand(host: host.name, token: token), captureErrors: false))
    }

    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
        let process = process, gate = gate
        let read = DispatchSemaphore(value: 0)
        let end: @Sendable () -> Void = {
            if gate.end() { DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } } }
        }
        // a separate typed closure: an inline one given to Thread can inherit the main actor (#1145)
        let reader: @Sendable () -> Void = {
            defer { read.signal() }
            var unread = Data()
            while true {
                let chunk = process.read()
                if chunk.isEmpty { break }
                unread.append(chunk)
                while let newline = unread.firstIndex(of: 0x0A) {
                    var line = Data(unread[unread.startIndex..<newline])
                    unread.removeSubrange(unread.startIndex...newline)
                    if line.last == 0x0D { line.removeLast() }
                    let taken = line
                    guard gate.take() else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { onLine(taken) } }
                }
            }
            end()
        }
        // the helper's exit ends the channel though a process it started still holds the pipe, as a local server's does;
        // the reader first gets a moment for the lines the helper wrote before it exited
        let waiter: @Sendable () -> Void = {
            process.waitUntilExit()
            _ = read.wait(timeout: .now() + 1)
            end()
        }
        Thread(block: reader).start()
        Thread(block: waiter).start()
    }

    func send(_ line: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, process.isRunning else { return false }
        process.write(line)
        return true
    }

    func lineHandled() { gate.give() }

    func close() {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        guard first else { return }
        gate.close()
        process.closeInput()
        if process.isRunning { process.terminate() }
    }
}

/// PageLineGate bounds the inbound lines a channel holds, as the Mac's `RemotePagePermits` does: the reader takes a permit
/// per line and waits at the bound, a handled line gives it back; `end` answers true only to the first caller.
private final class PageLineGate: @unchecked Sendable {
    private let state = NSCondition()
    private var free: Int
    private var closed = false
    private var ended = false

    init(_ count: Int) { free = count }

    func take() -> Bool {
        state.lock()
        defer { state.unlock() }
        while !closed, free == 0 { state.wait() }
        guard !closed else { return false }
        free -= 1
        return true
    }

    func give() {
        state.lock()
        free += 1
        state.broadcast()
        state.unlock()
    }

    func close() {
        state.lock()
        closed = true
        state.broadcast()
        state.unlock()
    }

    func end() -> Bool {
        state.lock()
        defer { state.unlock() }
        guard !ended else { return false }
        ended = true
        return true
    }
}
