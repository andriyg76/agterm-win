import Testing
@testable import AgtermWinKit

struct TerminalChoiceTests {
    @Test func anAbsentValueIsKeptAsAbsentAndDeletedOnRestore() {
        #expect(TerminalChoice.saved(nil) == "")
        #expect(TerminalChoice.restored(TerminalChoice.saved(nil), format: TerminalChoice.format) == nil)
    }

    @Test func aPresentValueComesBackAsItWas() {
        let wt = "{E12CFF52-A866-4C77-9A90-F570A7AA2C6B}"
        #expect(TerminalChoice.restored(TerminalChoice.saved(wt), format: TerminalChoice.format) == wt)
        // Settings' own Let Windows decide, saved in this format, is written back as it was
        #expect(TerminalChoice.restored(TerminalChoice.saved(TerminalChoice.windowsDecides), format: TerminalChoice.format)
            == TerminalChoice.windowsDecides)
    }

    @Test func anEarlierBuildsZeroIsDeleted() {
        #expect(TerminalChoice.restored(TerminalChoice.windowsDecides, format: nil) == nil)
        #expect(TerminalChoice.restored("{e12cff52-a866-4c77-9a90-f570a7aa2c6b}", format: nil) == "{e12cff52-a866-4c77-9a90-f570a7aa2c6b}")
        #expect(TerminalChoice.restored(nil, format: nil) == nil)
    }
}
