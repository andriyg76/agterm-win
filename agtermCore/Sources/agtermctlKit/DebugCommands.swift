import ArgumentParser
import Foundation
import agtermCore

/// DebugCommands holds diagnostics for bug reports (#892).
struct DebugCommands: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "debug",
        abstract: "Diagnostics for bug reports.",
        subcommands: [Counters.self])

    struct Counters: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Switch the performance counters of agterm-win or agterm-server on or off, or read whether they are on.",
            discussion: """
            start switches them on (counters already on are left as they are); stop switches them off and prints the file \
            they were written to, perf/<program>-<time>.json in that program's state directory; status prints on or off. \
            With --socket naming agterm-server's socket it switches the server's own counters. The file holds kinds, \
            counts, times and sizes only: no titles, commands, paths, host names or terminal text.
            """)

        @OptionGroup var options: BasicOptions

        @Argument(help: "start, stop or status.")
        var action: String = "status"

        func validate() throws {
            guard PerfCounters.Action(rawValue: action.lowercased()) != nil else {
                throw ValidationError("the action is start, stop or status")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .debugCounters, target: action.lowercased())
        }
    }
}
