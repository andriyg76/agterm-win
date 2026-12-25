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

    private func walk(_ start: OnboardingProgress, hooksOn: Bool = false, stopAfter: OnboardingStep? = nil)
        -> (shown: [OnboardingStep], progress: OnboardingProgress) {
        var progress = start
        var shown: [OnboardingStep] = []
        while let step = OnboardingStep.next(progress, hooksOn: hooksOn) {
            shown.append(step)
            progress = progress.settling(step)
            if step == stopAfter { break }
        }
        return (shown, progress)
    }

    @Test func aNewProfileSeesLookThenPlacesThenAgentsThenSystem() {
        let run = walk(OnboardingProgress(last: 0))
        #expect(run.shown == [.look, .places, .agents, .system])
        #expect(OnboardingStep.remaining(OnboardingProgress(last: 0)) == run.shown)
        #expect(run.progress == OnboardingProgress(last: 5))
        #expect(run.progress.savedDone == nil)
    }

    @Test func anInterruptedNewProfileResumesWhereItStoppedAndOlderBuildsStillShowTheirSteps() {
        let afterLook = walk(OnboardingProgress(last: 0), stopAfter: .look).progress
        // 0.49 builds read only the number: still 0, so they show their welcome and keep hooks off until answered
        #expect(afterLook.last == 0 && afterLook.savedDone == [4])
        #expect(walk(OnboardingProgress(last: afterLook.last, done: afterLook.savedDone)).shown == [.places, .agents, .system])

        let afterAgents = walk(OnboardingProgress(last: 0), stopAfter: .agents).progress
        #expect(afterAgents.last == 2 && afterAgents.savedDone == [4, 5])
        #expect(walk(OnboardingProgress(last: 2, done: [4, 5])).shown == [.system])
    }

    @Test func anExistingOrRolledBackProfileNeverSeesLookAndSettlesPlacesOnce() {
        // finished 0.49.2 (3), the agents step only (2), the original welcome only (1); a 0.49 build drops `done`
        #expect(walk(OnboardingProgress(last: 3)).shown == [.places])
        #expect(walk(OnboardingProgress(last: 3)).progress == OnboardingProgress(last: 5))
        #expect(walk(OnboardingProgress(last: 2)).shown == [.places, .system])
        #expect(walk(OnboardingProgress(last: 1)).shown == [.places, .agents, .system])
        #expect(walk(OnboardingProgress(last: 1), hooksOn: true).shown == [.places, .system])
        #expect(OnboardingStep.next(OnboardingProgress(last: 5)) == nil)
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
