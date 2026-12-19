import Testing
import agtermCore

struct OnboardingStepTests {
    @Test func migrateOnlyOriginalWelcome() {
        #expect(OnboardingStep.progress(saved: nil, welcomeShown: nil, hasPriorState: false) == 0)
        #expect(OnboardingStep.progress(saved: nil, welcomeShown: true, hasPriorState: false) == 1)
        #expect(OnboardingStep.progress(saved: nil, welcomeShown: nil, hasPriorState: true) == 1)
        #expect(OnboardingStep.progress(saved: 0, welcomeShown: true, hasPriorState: true) == 0)
        #expect(OnboardingStep.progress(saved: 99, welcomeShown: nil, hasPriorState: false) == 99)
    }

    @Test func resumeInReleaseOrder() {
        var completed = 0
        for step in OnboardingStep.allCases {
            #expect(OnboardingStep.next(after: completed) == step)
            completed = step.rawValue
        }
        #expect(OnboardingStep.next(after: completed) == nil)
        #expect(OnboardingStep.next(after: Int.max) == nil)
    }

    @Test func hookInstallRespectsWelcomeAndRetriesMigratedProfiles() {
        #expect(OnboardingStep.shouldInstallHooks(progress: 1, choice: nil))
        #expect(OnboardingStep.shouldInstallHooks(progress: nil, choice: nil))
        #expect(OnboardingStep.shouldInstallHooks(progress: 1, choice: true))
        #expect(!OnboardingStep.shouldInstallHooks(progress: 1, choice: false))
        #expect(!OnboardingStep.shouldInstallHooks(progress: 0, choice: nil))
        #expect(!OnboardingStep.shouldInstallHooks(progress: 0, choice: true))
    }
}
