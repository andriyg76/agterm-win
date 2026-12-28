import Foundation
import agtermCore

/// ReplicaPageServeClient holds one page-serve helper on a remote for a page's life: file reads, a log page's tail
/// reads and a file page's bridge requests go over it one at a time, off the main thread, since every read blocks on the helper's output.
final class ReplicaPageServeClient: @unchecked Sendable {
    private let process: HiddenProcess
    private let queue = DispatchQueue(label: "agterm.page-channel")
    // queue-confined
    private var nextID = 0
    private var unread = Data()
    private let lock = NSLock()
    private var finished = false

    private init(process: HiddenProcess) {
        self.process = process
    }

    @MainActor
    static func start(host: RemoteHost, token: String) throws -> ReplicaPageServeClient {
        let argv = try RemoteSession.pageServeCommand(host: host.name, token: token)
        return ReplicaPageServeClient(process: try host.start(argv, captureErrors: true))
    }

    func close() {
        lock.lock()
        let first = !finished
        finished = true
        lock.unlock()
        guard first else { return }
        process.closeInput()
        if process.isRunning { process.terminate() }
    }

    /// fetch reads `path` on the origin and returns the assembled bytes, failing past `maxBytes`.
    func fetch(path: String, maxBytes: Int = .max) async throws -> (mime: String, data: Data) {
        try await run { id in
            try self.send(.resource(id: id, path: path))
            var buffer = Data(), mime = "text/html"
            while let frame = try self.frame(for: id) {
                switch frame {
                case .head(_, let mimeType): mime = mimeType
                case .chunk(_, let chunk):
                    buffer.append(chunk)
                    if buffer.count > maxBytes { throw RemoteHost.Failure.reply("the file is larger than offered") }
                case .end: return (mime, buffer)
                case .failure(_, let error): throw RemoteHost.Failure.reply(error)
                default: continue
                }
            }
            throw RemoteHost.Failure.reply("page channel ended before the file arrived" + self.endReason())
        }
    }

    /// logTail reads the log page's tail on the origin, or nil when the file still matches `stamp`.
    func logTail(unchangedFrom stamp: BoundedFile.FileStamp?) async throws -> BoundedFile.TailRead? {
        try await run { id in
            try self.send(.logTail(id: id, stamp: stamp))
            var buffer = Data(), head: (stamp: BoundedFile.FileStamp, offset: Int)?
            while let frame = try self.frame(for: id) {
                switch frame {
                case .logUnchanged: return nil
                case .logHead(_, let stamp, let offset): head = (stamp, offset)
                case .chunk(_, let chunk): buffer.append(chunk)
                case .end:
                    guard let head else { throw RemoteHost.Failure.reply("log tail ended without its head") }
                    return BoundedFile.TailRead(data: buffer, offset: head.offset, stamp: head.stamp)
                case .failure(_, let error): throw RemoteHost.Failure.reply(error)
                default: continue
                }
            }
            throw RemoteHost.Failure.reply("page channel ended before the log arrived" + self.endReason())
        }
    }

    /// bridge sends a page's request, as the page wrote it, to the origin, which places and runs it; the reply is the
    /// origin's response envelope as JSON text.
    func bridge(request: String) async throws -> String {
        try await run { id in
            try self.send(.bridge(id: id, request: request))
            while let frame = try self.frame(for: id) {
                switch frame {
                case .reply(_, let response): return response
                case .failure(_, let error): throw RemoteHost.Failure.reply(error)
                default: continue
                }
            }
            throw RemoteHost.Failure.reply("page channel ended before the reply arrived" + self.endReason())
        }
    }

    private func run<T: Sendable>(_ body: @escaping @Sendable (Int) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                self.nextID += 1
                continuation.resume(with: Result { try body(self.nextID) })
            }
        }
    }

    private func send(_ frame: PageServeFrame) throws {
        lock.lock()
        let closed = finished
        lock.unlock()
        if closed { throw RemoteHost.Failure.reply("page channel closed") }
        try process.write(try PageServeCodec.encode(frame))
    }

    /// frame is the next frame for request `id`, skipping any left over from an earlier one; nil at end of output.
    private func frame(for id: Int) throws -> PageServeFrame? {
        while let line = readLine() {
            let frame = try PageServeCodec.decode(line)
            if frame.id == id { return frame }
        }
        return nil
    }

    // what the helper said on its way out, so a channel the origin refused names why
    private func endReason() -> String {
        let said = String(decoding: process.readErrorsToEnd().prefix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? "" : ": \(said)"
    }

    private func readLine() -> Data? {
        while true {
            if let newline = unread.firstIndex(of: 0x0A) {
                let line = unread[unread.startIndex..<newline]
                unread.removeSubrange(unread.startIndex...newline)
                return Data(line.last == 0x0D ? line.dropLast() : line)
            }
            let chunk = process.read()
            if chunk.isEmpty { return nil }
            unread.append(chunk)
        }
    }
}
