import Foundation
import Testing
#if os(Windows)
import WinSDK
#endif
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
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { CloseHandle(HANDLE(bitPattern: held)) }
        try WindowsFileReplace.replace(file, with: Data("new".utf8))
        #expect(try String(contentsOf: file, encoding: .utf8) == "new")
    }
    #endif
}
