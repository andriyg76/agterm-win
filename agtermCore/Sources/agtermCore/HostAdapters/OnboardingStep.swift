/// Append new steps in release order with increasing IDs. Never reuse or renumber a shipped ID.
/// The saved number belongs to the user profile and is independent of the app version.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    case agents = 1

    /// Only the original welcome is first-run-only. Existing profiles still get later steps.
    /// An explicit zero means the first launch was interrupted before the user answered.
    public static func progress(saved: Int?, welcomeShown: Bool?, hasPriorState: Bool) -> Int {
        if let saved { return saved }
        return FirstRunWelcome.isDue(welcomeShown: welcomeShown, hasPriorState: hasPriorState) ? 0 : agents.rawValue
    }

    public static func next(after completed: Int) -> Self? {
        allCases.first { $0.rawValue > completed }
    }

    /// Existing profiles without a saved choice retain the pre-onboarding install retry.
    public static func shouldInstallHooks(progress: Int?, choice: Bool?) -> Bool {
        progress != 0 && (choice ?? true)
    }
}
