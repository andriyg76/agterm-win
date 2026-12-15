import ArgumentParser
import Foundation
import agtermCore

/// TestHooksCommand prints the test hooks this agtermctl honors in its environment, so a case asks instead of guessing
/// from a seam's output (#670). Local only.
struct TestHooksCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "test-hooks",
        abstract: "Print the test hooks AGTERM_TEST_HOOKS turns on for this agtermctl, as JSON.",
        shouldDisplay: false)

    func run() throws {
        let enabled = TestHook.allCases.filter { TestHooks.enabled($0) }.map(\.rawValue)
        let data = try JSONSerialization.data(withJSONObject: ["enabled": enabled], options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }
}
