import Foundation

/// TestHook is a seam a test or demo instance turns on at run time, so a release build runs the cases a debug one does
/// (#670). New seams join this list instead of hiding behind `#if DEBUG`.
public enum TestHook: String, CaseIterable, Sendable {
    /// `AGTERM_SSH_FIXTURE` stands in for the home, host key directory and sshd_config (`HostIdentity.current`)
    case sshFixture = "ssh-fixture"
    /// the waits `TestHooks.deadline` reads take `shortDeadlineScale` of their time, so a case reaches a timeout's
    /// outcome without waiting it out
    case shortDeadlines = "short-deadlines"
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

    public static let shortDeadlineScale = 0.3

    public static func deadline(_ seconds: Double,
                                environment: [String: String] = ProcessInfo.processInfo.environment) -> Double {
        enabled(.shortDeadlines, environment: environment) ? seconds * shortDeadlineScale : seconds
    }

    public static func listed(in environment: [String: String]) -> Set<TestHook> {
        Set((environment[variable] ?? "").split(separator: ",").compactMap {
            TestHook(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
    }
}
