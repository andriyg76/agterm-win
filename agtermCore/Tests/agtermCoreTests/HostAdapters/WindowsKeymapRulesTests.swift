import Testing
@testable import agtermCore

struct WindowsKeymapRulesTests {
    @Test func aReservedChordIsReportedForEveryBindingStartingWithIt() {
        let (keymap, _) = parseKeymap("map ctrl+shift+v|ctrl+shift+q>x new_session\n")
        let messages = WindowsKeymapRules.diagnostics(for: keymap).map(\.message)
        #expect(messages.contains("ctrl+shift+v for 'new_session' is Paste's on Windows"))
        #expect(messages.contains("ctrl+shift+q>x for 'new_session' is Quit's on Windows"))
    }

    @Test func onlyAMappedActionWindowsLacksIsReported() {
        let (keymap, _) = parseKeymap("map ctrl+alt+d attach_remote\nmap ctrl+alt+e toggle_sidebar\n")
        let unavailable = WindowsKeymapRules.diagnostics(for: keymap).map(\.message).filter { $0.contains("not available") }
        #expect(unavailable == ["'attach_remote' is not available on Windows"])
    }

    #if os(Windows) // the shipped defaults are Windows' only in a Windows build
    @Test func theShippedDefaultsBreakNoRule() {
        #expect(WindowsKeymapRules.diagnostics(for: parseKeymap("").keymap).isEmpty)
    }
    #endif
}
