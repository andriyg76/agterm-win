import Foundation
import Testing
#if os(Windows)
import WinSDK
#endif
@testable import agtermCore

#if os(Windows)
/// HeldRetries counts the retries a held file caused.
private final class HeldRetries: @unchecked Sendable {
    private let lock = NSLock()
    private var seen = 0

    var total: Int { lock.withLock { seen } }

    /// count records one retry and returns how many came before it.
    func count() -> Int {
        lock.withLock {
            defer { seen += 1 }
            return seen
        }
    }
}
#endif

struct AtomicWriteTests {
    @Test func replacingTheSameFileInQuickSuccessionKeepsEveryWrite() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-atomic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("state.json")
        for index in 0..<200 {
            try "\(index)".writeAtomically(to: file)
            #expect(try String(contentsOf: file, encoding: .utf8) == "\(index)")
        }
    }

    #if os(Windows)
    // a phone pairing failed with Win32 error 5 when another handle held authorized_keys for a moment
    @Test func aReplaceWaitsOutAHandleHeldForAMoment() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-atomic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("authorized_keys")
        try Data("old".utf8).write(to: file)
        let handle = file.path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, GENERIC_READ, DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        let held = try #require(handle.flatMap { $0 == INVALID_HANDLE_VALUE ? nil : Int(bitPattern: $0) })
        // the handle closes when the replace meets it, not on a clock that a loaded run outlasts
        let retries = HeldRetries()
        try HeldRetry.$observer.withValue({
            if retries.count() == 0 { _ = CloseHandle(HANDLE(bitPattern: held)) }
        }) {
            try WindowsFileReplace.replace(file, with: Data("new".utf8))
        }
        #expect(retries.total >= 1, "the replace never met the held handle")
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
    }
    #endif
}
