import Foundation

/// UserManagerState is what a POSIX host's systemd user manager answers, which a start or install of agterm-server needs.
public enum UserManagerState: Equatable, Sendable {
    /// ready also covers a host where systemd is not pid 1 (a container): the server then runs detached
    case ready
    /// the manager runs but its bus is unreachable, as under WSLg's mount over /run/user/<uid>; waiting does not help
    case busHidden
    case notRunning
    /// the host could not run the probe at all
    case unreachable

    /// probeLine exits 0 ready, 4 bus hidden, 3 no manager; any other exit is the transport failing.
    public static let probeLine = "[ \"$(cat /proc/1/comm 2>/dev/null)\" = systemd ] || exit 0; "
        + "systemctl --user show-environment >/dev/null 2>&1 && exit 0; pgrep -u \"$(id -u)\" -x systemd >/dev/null && exit 4; exit 3"

    static let probeMarker = "agterm-user-manager"

    /// probeCommand runs `probeLine` on a POSIX host and prints its exit after a marker, for a caller that reads output only.
    public static func probeCommand(_ connection: TerminfoInstall.Connection, ssh: String = "ssh",
                                    remotes: RemoteCommands = .current) throws -> [String] {
        try ServerInstall.posixCommand(connection, ssh: ssh, remotes: remotes, script: "(\(probeLine)); echo \(probeMarker) $?")
    }

    public init(probeOutput: Data) {
        let code = RemoteCommands.outputText(probeOutput).split(whereSeparator: \.isNewline).lazy
            .compactMap { line -> Int32? in
                let words = line.split(separator: " ")
                return words.count == 2 && words[0] == Self.probeMarker ? Int32(words[1]) : nil
            }.first
        self.init(probeExit: code ?? -1)
    }

    public init(probeExit: Int32) {
        switch probeExit {
        case 0: self = .ready
        case 4: self = .busHidden
        case 3: self = .notRunning
        default: self = .unreachable
        }
    }
}

/// RemoteSetup is a remote host's setup as ordered steps, for the integrations wizard, the Integrations page and
/// `server probe --json`. Steps carry ids only; the app words them, and `detail` is the host's own text, untranslated.
public enum RemoteSetup {
    public enum StepID: String, Equatable, Sendable, CaseIterable {
        case reachable, release, server, running, userManager
    }

    public enum State: String, Equatable, Sendable {
        case done, action, needsRoot, failed, skipped
    }

    public struct Step: Equatable, Sendable {
        public let id: StepID
        public let state: State
        public let reason: String?
        public let detail: String?

        public init(_ id: StepID, _ state: State, reason: String? = nil, detail: String? = nil) {
            self.id = id
            self.state = state
            self.reason = reason
            self.detail = detail
        }
    }

    /// Next is the one action a wizard offers for the host; `none` means it attaches as it is.
    public enum Next: String, Equatable, Sendable {
        case none, install, update, start, askVersion, askTerminal, startTerminal, refuse
    }

    public struct Report: Equatable, Sendable {
        public let steps: [Step]
        public let next: Next

        public init(steps: [Step], next: Next) {
            self.steps = steps
            self.next = next
        }

        public func step(_ id: StepID) -> Step? { steps.first { $0.id == id } }
    }

    /// unreachable is the report for a host whose command failed before it said what it is.
    public static func unreachable(_ detail: String) -> Report {
        Report(steps: [Step(.reachable, .failed, reason: "unreachable", detail: detail)] + skipped(after: .reachable), next: .refuse)
    }

    /// report reads a probed host: what agterm-server offers its platform, what runs and is installed there (nil when the
    /// facts read failed), the step `RemoteHostState.action` chose, and its user manager (nil where none was asked).
    public static func report(server: RemoteHostProbe.Server, facts: RemoteHostState.Facts?, action: RemoteHostState.Action?,
                              userManager: UserManagerState?) -> Report {
        var steps = [Step(.reachable, .done)]
        guard server.target != nil else {
            let reason = if case .unavailable(let why) = server { why } else { "" }
            steps.append(Step(.release, .failed, reason: "noRelease", detail: reason))
            return Report(steps: steps + skipped(after: .release), next: .refuse)
        }
        steps.append(Step(.release, .done))
        guard let facts, let action else {
            steps.append(Step(.server, .failed, reason: "unanswered"))
            return Report(steps: steps + skipped(after: .server), next: .refuse)
        }
        steps.append(serverStep(facts, action: action))
        steps.append(runningStep(facts))
        steps.append(userManagerStep(userManager))
        return Report(steps: steps, next: next(action, installed: facts.installedServer))
    }

    private static func serverStep(_ facts: RemoteHostState.Facts, action: RemoteHostState.Action) -> Step {
        if case .terminal = facts.running { return Step(.server, .skipped, reason: "terminal") }
        switch action {
        case .askVersion(let installed, let shipped, _, _):
            return Step(.server, .action, reason: "versionDiffers", detail: "\(installed) \(shipped)")
        case .install where facts.installedServer != nil:
            return Step(.server, .action, reason: "versionDiffers", detail: facts.installedServer)
        default:
            guard let installed = facts.installedServer else {
                if case .server(let version) = facts.running { return Step(.server, .done, detail: version) }
                return Step(.server, facts.terminalInstalled ? .skipped : .action, reason: "notInstalled")
            }
            return Step(.server, .done, detail: installed)
        }
    }

    private static func runningStep(_ facts: RemoteHostState.Facts) -> Step {
        switch facts.running {
        case .server(let version): Step(.running, .done, detail: version)
        case .terminal(let version): Step(.running, .done, reason: "terminal", detail: version)
        case .cannotServe(let version): Step(.running, .failed, reason: "cannotServe", detail: version)
        case .nothing:
            if facts.terminalInstalled { Step(.running, .action, reason: "terminalStopped") }
            else if facts.installedServer != nil { Step(.running, .action, reason: "stopped") }
            else { Step(.running, .skipped, reason: "notInstalled") }
        }
    }

    private static func userManagerStep(_ state: UserManagerState?) -> Step {
        switch state {
        case nil: Step(.userManager, .skipped)
        case .ready: Step(.userManager, .done)
        case .busHidden: Step(.userManager, .needsRoot, reason: "busHidden")
        case .notRunning: Step(.userManager, .action, reason: "notRunning")
        case .unreachable: Step(.userManager, .failed, reason: "unreachable")
        }
    }

    private static func next(_ action: RemoteHostState.Action, installed: String?) -> Next {
        switch action {
        case .attach: .none
        case .install: installed == nil ? .install : .update
        case .startServer: .start
        case .askVersion: .askVersion
        case .startServerOrWait: .askTerminal
        case .startTerminal: .startTerminal
        case .refuse: .refuse
        }
    }

    private static func skipped(after id: StepID) -> [Step] {
        StepID.allCases.drop(while: { $0 != id }).dropFirst().map { Step($0, .skipped) }
    }

    /// InstallOutcome reads the remote installer's exit: 3 installed with the agent hooks incomplete, 4 installed and not
    /// started until the user manager's next start.
    public enum InstallOutcome: String, Equatable, Sendable {
        case installed, hooksIncomplete, notStarted, failed

        public init(exitCode: Int32) {
            switch exitCode {
            case 0: self = .installed
            case 3: self = .hooksIncomplete
            case 4: self = .notStarted
            default: self = .failed
            }
        }
    }
}

extension RemoteSetup.Report {
    /// json is the report as `server probe --json` prints it under `setup`.
    public var json: [String: Any] {
        ["next": next.rawValue,
         "steps": steps.map { step in
             var object: [String: Any] = ["id": step.id.rawValue, "state": step.state.rawValue]
             if let reason = step.reason { object["reason"] = reason }
             if let detail = step.detail, !detail.isEmpty { object["detail"] = detail }
             return object
         }]
    }
}
