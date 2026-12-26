/// Steps are shown in declaration order; IDs only identify them. An ID is never reused for another step; moving a step
/// to a new, higher ID is how every profile, new or updating, is shown it once more.
/// The saved progress belongs to the user profile and is independent of the app version.
public enum OnboardingStep: Int, CaseIterable, Sendable {
    /// look sets mode, theme, text size and sidebar density, for a new profile only.
    case look = 4

    /// places offers agterm-server on WSL distributions, Docker containers and ssh hosts, to a new profile or one with
    /// no server.
    case places = 5

    /// agents offers the status hooks and the skill. It was 1; 2 offers them once more to a profile that
    /// skipped them, since 0.49.2 replaced the hooks (#893).
    case agents = 2

    /// system offers agterm as Windows' default terminal and as the ssh:// links' handler (#908, #909).
    case system = 3

    /// firstAgents is the agents step's first ID, which a profile from before saved progress had finished.
    public static let firstAgents = 1

    /// Only the original welcome is first-run-only. Existing profiles still get later steps.
    /// An explicit zero means the first launch was interrupted before the user answered.
    public static func progress(saved: Int?, welcomeShown: Bool?, hasPriorState: Bool) -> Int {
        if let saved { return saved }
        return FirstRunWelcome.isDue(welcomeShown: welcomeShown, hasPriorState: hasPriorState) ? 0 : firstAgents
    }

    /// next is the first step of `progress` still to settle. A profile whose hooks agterm keeps up to date (`hooksOn`)
    /// has nothing to answer on the agents step, and only a new profile is shown the look step; both are passed over.
    public static func next(_ progress: OnboardingProgress, hooksOn: Bool = false) -> Self? {
        allCases.first { step in
            !progress.isSettled(step) && !(hooksOn && step == .agents) && !(step == .look && !progress.isNew)
        }
    }

    /// remaining are the steps `next` would offer one after another from `progress`, for a "Step 1 of 4" count.
    public static func remaining(_ progress: OnboardingProgress, hooksOn: Bool = false) -> [Self] {
        var progress = progress
        var steps: [Self] = []
        while let step = next(progress, hooksOn: hooksOn) {
            steps.append(step)
            progress = progress.settling(step)
        }
        return steps
    }

    /// Existing profiles without a saved choice retain the pre-onboarding install retry.
    public static func shouldInstallHooks(progress: Int?, choice: Bool?) -> Bool {
        progress != 0 && (choice ?? true)
    }
}

/// OnboardingProgress is what a profile has settled: every step with an ID up to `last`, and the steps in `done`.
/// `last` is the number 0.49 builds read, which show their own steps above it. It grows only over a run of settled
/// IDs, so a step settled out of ID order waits in `done`, and an older build never skips a step it still has to show.
public struct OnboardingProgress: Equatable, Sendable {
    public private(set) var last: Int
    public private(set) var done: Set<Int>

    public init(last: Int, done: [Int]? = nil) {
        self.last = last
        self.done = Set((done ?? []).filter { $0 > last })
    }

    /// isNew is a profile whose first launch has not yet answered a step older builds know.
    public var isNew: Bool { last == 0 }

    public func isSettled(_ step: OnboardingStep) -> Bool {
        step.rawValue <= last || done.contains(step.rawValue)
    }

    /// settling marks `step` answered, or passed over with nothing to ask, and with it every step shown before it,
    /// which was answered or passed over to reach it.
    public func settling(_ step: OnboardingStep) -> Self {
        var next = self
        for earlier in OnboardingStep.allCases {
            next.done.insert(earlier.rawValue)
            if earlier == step { break }
        }
        for id in OnboardingStep.allCases.map(\.rawValue).sorted() where id > next.last {
            guard next.done.contains(id) else { break }
            next.last = id
        }
        next.done = next.done.filter { $0 > next.last }
        return next
    }

    /// savedDone is `done` as the settings file keeps it: nil when empty, so a finished profile writes no key.
    public var savedDone: [Int]? { done.isEmpty ? nil : done.sorted() }
}
