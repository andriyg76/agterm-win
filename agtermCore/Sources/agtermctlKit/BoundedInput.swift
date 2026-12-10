import Foundation
#if os(Windows)
import ucrt
#endif

/// BoundedInput reads input another process writes and closes, within a size and a time limit.
enum BoundedInput {
    /// read returns what `fd` holds up to its end; nil past `limit` bytes, once `deadline` passes, or on a read error,
    /// so a stalled or runaway writer never holds the caller.
    static func read(from fd: Int32, limit: Int, until deadline: Date) -> Data? {
        #if os(Windows)
        return blockingRead(from: fd, limit: limit, until: deadline, line: false)
        #else
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return nil }
            var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, Int32(min(left, 1) * 1000))
            if count < 0, errno != EINTR { return nil }
            guard count > 0 else { continue }
            let got = Foundation.read(fd, &buffer, buffer.count)
            if got < 0, errno == EINTR { continue }
            guard got >= 0 else { return nil }
            if got == 0 { return data }
            data.append(buffer, count: got)
            guard data.count <= limit else { return nil }
        }
        #endif
    }

    #if os(Windows)
    /// blockingRead is `read` for a pipe or console, which cannot be polled: a thread reads, and the caller stops waiting
    /// at `deadline`, leaving that thread blocked until the process exits. With `line` it stops at a line feed, which it
    /// leaves out, and input ending without one is nil.
    static func blockingRead(from fd: Int32, limit: Int, until deadline: Date, line: Bool) -> Data? {
        final class Outcome: @unchecked Sendable {
            var data: Data?
            let done = DispatchSemaphore(value: 0)
        }
        let outcome = Outcome()
        let reader: @Sendable () -> Void = {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: line ? 1 : 16 * 1024)
            defer { outcome.done.signal() }
            while true {
                let got = Int(_read(fd, &buffer, UInt32(buffer.count)))
                guard got >= 0 else { return }
                if got == 0 {
                    if !line { outcome.data = data }
                    return
                }
                if line, buffer[0] == 0x0A {
                    outcome.data = data
                    return
                }
                data.append(buffer, count: got)
                guard data.count <= limit else { return }
            }
        }
        Thread.detachNewThread(reader)
        guard outcome.done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else { return nil }
        return outcome.data
    }
    #endif
}
