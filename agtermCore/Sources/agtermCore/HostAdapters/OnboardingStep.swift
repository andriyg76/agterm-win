/// Append new steps with increasing IDs, in the order they are shown. An ID is never reused for another step; moving a
/// step to a new, higher ID is how every profile, new or updating, is shown it once more.
/// The saved number belongs to the user profile and is independent of the app version.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    /// agents offers the status hooks and the skill. It was 1; 2 offers them once more to a profile that
    /// skipped them, since 0.49.2 replaced the hooks (#893).
    case agents = 2

    /// firstAgents is the agents step's first ID, which a profile from before saved progress had finished.
    public static let firstAgents = 1

    /// system offers agterm as Windows' default terminal and as the ssh:// links' handler (#908, #909).
    case system = 3

    /// Only the original welcome is first-run-only. Existing profiles still get later steps.
    /// An explicit zero means the first launch was interrupted before the user answered.
    public static func progress(saved: Int?, welcomeShown: Bool?, hasPriorState: Bool) -> Int {
        if let saved { return saved }
        return FirstRunWelcome.isDue(welcomeShown: welcomeShown, hasPriorState: hasPriorState) ? 0 : firstAgents
    }

    /// next is the first step after `completed`; allCases are in ID order. A profile whose hooks agterm keeps up to date
    /// (`hooksOn`) has nothing to answer on the agents step, so it is passed over.
    public static func next(after completed: Int, hooksOn: Bool = false) -> Self? {
        allCases.first { $0.rawValue > completed && !(hooksOn && $0 == .agents) }
    }

    /// Existing profiles without a saved choice retain the pre-onboarding install retry.
    public static func shouldInstallHooks(progress: Int?, choice: Bool?) -> Bool {
        progress != 0 && (choice ?? true)
    }
}
