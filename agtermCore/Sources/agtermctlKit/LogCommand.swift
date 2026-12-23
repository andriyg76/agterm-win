import ArgumentParser
import agtermCore

/// LogCommand reads or sets the log level of the agterm-win or agterm-server on the socket.
struct LogCommand: RequestCommand {
    static let configuration = CommandConfiguration(
        commandName: "log",
        abstract: "Print or set what the log of agterm-win, or of the agterm-server on --socket, keeps.",
        discussion: """
        Levels: off, error, warn (the default), debug, trace; each keeps its own lines and those of the levels before it.
        A change applies at once and holds until the program restarts. --log-level or AGTERM_LOG_LEVEL where it starts picks the
        level it starts at.
        """)

    @Argument(help: "off, error, warn, debug or trace; prints the level in effect when omitted.") var level: String?
    @OptionGroup var options: BasicOptions

    func validate() throws {
        guard let level, LogLevel.named(level) == nil else { return }
        throw ValidationError("the level is \(LogLevel.allCases.map(\.rawValue).joined(separator: ", "))")
    }

    func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .logLevel, target: level) }
}
