import Foundation

/// TestHook is a seam a test or demo instance turns on at run time, so a release build runs the cases a debug one does
/// (#670). New seams join this list instead of hiding behind `#if DEBUG`.
public enum TestHook: String, CaseIterable, Sendable {
    /// Show the welcome in an isolated Windows test instance with preconfigured dialog style.
    case welcome = "welcome"
    /// `AGTERM_SSH_FIXTURE` stands in for the home, host key directory and sshd_config (`HostIdentity.current`)
    case sshFixture = "ssh-fixture"
    /// the waits `TestHooks.deadline` reads take `shortDeadlineScale` of their time, so a case reaches a timeout's
    /// outcome without waiting it out
    case shortDeadlines = "short-deadlines"
    /// an isolated Windows test instance writes the taskbar Jump List too, which only the user's own agterm does otherwise
    case jumpList = "jump-list"
    /// `AGTERM_WIN_TEST_ATTACHES_GONE` remote pane attaches find no daemon, as a pane the server announced too early does
    case attachesGone = "attaches-gone"
    /// `AGTERM_WIN_TEST_SSH_AGENT` (missing, stopped or running) stands in for Windows' SSH agent as Settings ▸ System and
    /// an `ssh://` link find it, so a case covers each state without touching the machine's ssh-agent service
    case sshAgent = "ssh-agent"
    /// `AGTERM_WIN_TEST_STEP_MS` milliseconds a Windows session step holds the window after it switches, so a held key's
    /// repeats queue up and Windows merges them on any machine, as on a loaded one
    case slowSessionStep = "slow-session-step"
    /// each Windows page's first browser start is held back twice its start limit, or until the file
    /// `AGTERM_WIN_TEST_BROWSER_RELEASE` names exists, as a browser that answers late does, so a case sees the page fail,
    /// come up after all, and start again at once on Reload
    case pageBrowserLate = "page-browser-late"
}

/// TestHooks reads `AGTERM_TEST_HOOKS`, a comma-separated list of hook names, in every build.
public enum TestHooks {
    public static let variable = "AGTERM_TEST_HOOKS"

    public static func enabled(_ hook: TestHook,
                               environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        listed(in: environment).contains(hook)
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
