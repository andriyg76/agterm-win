import Foundation

/// TestHook is a seam a test or demo instance turns on at run time, so a release build runs the cases a debug one does
/// (#670). New seams join this list instead of hiding behind `#if DEBUG`.
public enum TestHook: String, CaseIterable, Sendable {
    /// `AGTERM_SSH_FIXTURE` stands in for the home, host key directory and sshd_config (`HostIdentity.current`)
    case sshFixture = "ssh-fixture"
    /// `AGTERM_DEADLINE_SCALE`, a factor in (0, 1), shortens the waits `TestHooks.deadline` reads, so a case reaches a
    /// timeout's outcome without waiting it out
    case deadlineScale = "deadline-scale"
}

/// TestHooks reads `AGTERM_TEST_HOOKS`, a comma-separated list of hook names. A debug build has every hook on, as
/// upstream's `#if DEBUG` did, so its UI tests need no switch.
public enum TestHooks {
    public static let variable = "AGTERM_TEST_HOOKS"

    public static func enabled(_ hook: TestHook,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        #if DEBUG
        return true
        #else
        return listed(in: environment).contains(hook)
        #endif
    }

    /// deadline is `seconds`, scaled by `AGTERM_DEADLINE_SCALE` under the `deadline-scale` hook. The factor is a second
    /// switch because a debug build has every hook on.
    public static func deadline(_ seconds: Double,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> Double {
        guard enabled(.deadlineScale, environment: environment),
              let scale = environment["AGTERM_DEADLINE_SCALE"].flatMap { Double($0) }, scale > 0, scale < 1 else {
            return seconds
        }
        return seconds * scale
    }

    public static func listed(in environment: [String: String]) -> Set<TestHook> {
        Set((environment[variable] ?? "").split(separator: ",").compactMap {
            TestHook(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
    }
}
