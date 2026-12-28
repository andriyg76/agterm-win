import Foundation
import agtermCore

/// PageServeProcessTransport carries a page channel over a page-serve helper's pipes for the core's `PageServeClient`,
/// whose requests interleave as `ReplicaPageServeClient`'s cannot: a review's replica sends edits while its page reads.
final class PageServeProcessTransport: PageServeTransport, @unchecked Sendable {
    private let process: HiddenProcess
    private let lock = NSLock()
    private var closed = false

    init(_ process: HiddenProcess) { self.process = process }

    @MainActor
    static func start(host: RemoteHost, token: String) throws -> PageServeProcessTransport {
        PageServeProcessTransport(try host.start(try RemoteSession.pageServeCommand(host: host.name, token: token), captureErrors: false))
    }

    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
        // a separate typed closure: an inline one given to Thread can inherit the main actor (#1145)
        let reader: @Sendable () -> Void = { [self] in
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
                    DispatchQueue.main.async { MainActor.assumeIsolated { onLine(taken) } }
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } }
        }
        Thread(block: reader).start()
    }

    func send(_ line: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !closed, process.isRunning else { return false }
        process.write(line)
        return true
    }

    func lineHandled() {}

    func close() {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        guard first else { return }
        process.closeInput()
        if process.isRunning { process.terminate() }
    }
}
