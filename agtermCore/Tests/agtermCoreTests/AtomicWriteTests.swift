import Foundation
import Testing
@testable import agtermCore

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
}
