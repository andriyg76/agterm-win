import Foundation
#if os(Windows)
import ucrt
import WinSDK
#endif

/// PairInput is `phone pair --json`'s stdin: a thread reads it whole, so the end of input, which is how a client
/// over ssh says it went away, cancels the code while the command waits for a phone.
final class PairInput: @unchecked Sendable {
    struct Closed: Error {}

    private let lock = NSLock()
    private let arrived = DispatchSemaphore(value: 0)
    private var lines: [String] = []
    private var ended = false

    static func standardInput() -> PairInput {
        let input = PairInput()
        let reader: @Sendable () -> Void = { input.read(from: STDIN_FILENO) }
        Thread.detachNewThread(reader)
        #if os(Windows)
        // Win32-OpenSSH leaves a session's stdin open after the connection drops, so the end of input never comes (#752);
        // the session's own sshd process ending says the client went away
        if let session = sshSession() {
            let handle = Int(bitPattern: session)
            let watcher: @Sendable () -> Void = {
                WaitForSingleObject(HANDLE(bitPattern: handle), INFINITE)
                input.deliver { $0.ended = true }
            }
            Thread.detachNewThread(watcher)
        }
        #endif
        return input
    }

    #if os(Windows)
    /// sshSession is the nearest sshd ancestor of this process, the one serving its ssh session; nil outside one.
    static func sshSession() -> HANDLE? {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(snapshot) }
        var processes: [DWORD: (parent: DWORD, name: String)] = [:]
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var more = Process32FirstW(snapshot, &entry)
        while more {
            let name = withUnsafeBytes(of: entry.szExeFile) {
                String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
            }
            processes[entry.th32ProcessID] = (entry.th32ParentProcessID, name.lowercased())
            more = Process32NextW(snapshot, &entry)
        }
        var current = GetCurrentProcessId()
        for _ in 0..<8 {
            guard let parent = processes[current]?.parent, parent != 0, let process = processes[parent] else { return nil }
            if ["sshd.exe", "sshd-session.exe"].contains(process.name) { return OpenProcess(DWORD(SYNCHRONIZE), false, parent) }
            current = parent
        }
        return nil
    }
    #endif

    /// wait pauses up to `seconds`, dropping lines sent before a phone asked; it throws once input has ended.
    func wait(seconds: TimeInterval) throws {
        _ = arrived.wait(timeout: .now() + seconds)
        lock.lock()
        defer { lock.unlock() }
        lines.removeAll()
        if ended { throw Closed() }
    }

    /// line is the next whole line, nil once input ends or `deadline` passes.
    func line(until deadline: Date) -> String? {
        while true {
            lock.lock()
            if !lines.isEmpty {
                defer { lock.unlock() }
                return lines.removeFirst()
            }
            let done = ended
            lock.unlock()
            if done { return nil }
            guard arrived.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else { return nil }
        }
    }

    // a line past 64 bytes arrives empty, which no answer accepts
    func read(from fd: Int32) {
        var line = Data()
        var byte: UInt8 = 0
        while true {
            #if os(Windows)
            let got = Int(_read(fd, &byte, 1))
            #else
            let got = Foundation.read(fd, &byte, 1)
            if got < 0, errno == EINTR { continue }
            #endif
            guard got == 1 else { break }
            guard byte == 0x0A else {
                line.append(byte)
                continue
            }
            let text = line.count > 64 ? "" : String(decoding: line.last == 0x0D ? line.dropLast() : line, as: UTF8.self)
            line.removeAll()
            deliver { $0.lines.append(text) }
        }
        deliver { $0.ended = true }
    }

    func deliver(_ change: (PairInput) -> Void) {
        lock.lock()
        change(self)
        lock.unlock()
        arrived.signal()
    }
}
