import Testing
@testable import agtermCore

@Suite(.serialized) struct LogStateTests {
    @Test func logLevelReadsSetsAndRefuses() {
        let before = LogState.level
        defer { LogState.level = before }
        LogState.level = .warn
        #expect(LogState.answer(ControlRequest(cmd: .logLevel)).result?.text == "warn")
        #expect(LogState.answer(ControlRequest(cmd: .logLevel, target: "debug")).result?.text == "debug")
        #expect(LogState.level == .debug)
        let refused = LogState.answer(ControlRequest(cmd: .logLevel, target: "loud"))
        #expect(!refused.ok && refused.error == "no log level loud; use off, error, warn, debug, trace")
        #expect(LogState.level == .debug)
    }
}
