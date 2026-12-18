import Foundation
import Testing
@testable import agtermctlKit

struct PairInputTests {
    private func input(_ text: String) -> PairInput {
        let pipe = Pipe()
        pipe.fileHandleForWriting.write(Data(text.utf8))
        try? pipe.fileHandleForWriting.close()
        let input = PairInput()
        input.read(from: pipe.fileHandleForReading.fileDescriptor)
        return input
    }

    private var soon: Date { Date().addingTimeInterval(1) }

    @Test func linesArriveWithoutTheirLineEndThenEndOfInputReadsAsNil() {
        let input = input("y\r\nno\n")
        #expect(input.line(until: soon) == "y")
        #expect(input.line(until: soon) == "no")
        #expect(input.line(until: soon) == nil)
    }

    @Test func aLongLineCannotApprove() {
        let input = input(String(repeating: "y", count: 65) + "\n")
        #expect(input.line(until: soon) == "")
    }

    @Test func waitDropsLinesSentBeforeAPhoneAskedAndThrowsOnceInputEnded() {
        let input = input("y\n")
        #expect(throws: PairInput.Closed.self) { try input.wait(seconds: 0) }
        #expect(input.line(until: soon) == nil)
    }
}
