import Foundation
import Testing
@testable import agtermCore

struct BoundedFileTests {
    @Test func everyReadReturnsTheFilesBytesUnchanged() throws {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x41, 0x0D, 0x0A, 0x42])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try BoundedFile.read(path: file.path, maxBytes: 64).get() == bytes)
        #expect(try BoundedFile.readTail(path: file.path, maxBytes: 64).get()?.data == bytes)
    }
}
