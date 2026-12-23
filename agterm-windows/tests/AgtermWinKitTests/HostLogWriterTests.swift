import Foundation
import Testing
import agtermCore

struct HostLogWriterTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("hostlog-\(UUID().uuidString).log")

    private func lines(_ url: URL) throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { String($0.drop { $0 != " " }.dropFirst()) }
    }

    @Test func appendsBesideAnotherWriter() throws {
        let writer = HostLog.Writer(file)
        writer.append("one")
        HostLog.append("two", to: file)
        writer.append("three")
        #expect(try lines(file) == ["one", "two", "three"])
    }

    @Test func startsANewFileOnceTheOldOneIsDeleted() throws {
        let writer = HostLog.Writer(file)
        writer.append("before")
        try FileManager.default.removeItem(at: file)
        writer.append("after")
        #expect(try lines(file) == ["after"])
    }

    @Test func startsANewFileOnceTheOldOneIsRenamed() throws {
        let writer = HostLog.Writer(file)
        writer.append("before")
        let kept = URL(fileURLWithPath: file.path + ".kept")
        try FileManager.default.moveItem(at: file, to: kept)
        writer.append("after")
        writer.append("later")
        #expect(try lines(file) == ["after", "later"])
        #expect(try lines(kept) == ["before"])
    }

    @Test func movesAFullFileAndGoesOnInIt() throws {
        let writer = HostLog.Writer(file)
        writer.append("old")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: UInt8(ascii: "x"), count: HostLog.limit + 1))
        try handle.close()
        writer.append("new")
        writer.append("newer")
        #expect(try lines(file) == ["new", "newer"])
        let moved = URL(fileURLWithPath: file.path + ".1")
        #expect(try Data(contentsOf: moved).count > HostLog.limit)
    }

    @Test func keepsLinesWholeFromManyThreads() throws {
        let writer = HostLog.Writer(file)
        DispatchQueue.concurrentPerform(iterations: 200) { writer.append("line \($0)") }
        #expect(Set(try lines(file)) == Set((0..<200).map { "line \($0)" }))
    }

    @Test func losesNoLineWhileAnotherWriterMovesTheFullFile() throws {
        try Data(repeating: UInt8(ascii: "x"), count: HostLog.limit - 2000).write(to: file)
        let writer = HostLog.Writer(file)
        // two writers with locks of their own fill the file past the limit together
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            if index % 2 == 0 { writer.append("line \(index)") } else { HostLog.append("line \(index)", to: file) }
        }
        let text = try [file, URL(fileURLWithPath: file.path + ".1")].map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        #expect((0..<200).filter { !text.contains(" line \($0)\n") } == [])
    }
}
