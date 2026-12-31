import Foundation
import agtermCore

/// WSLServerHealth is what a probe of one distribution reported; `WSLServerEnsure` turns it into connect or install.
public enum WSLServerHealth: Equatable, Sendable {
    case distributionUnreachable(String)
    case missingInstall
    case versionUnknown(String)
    case versionMismatch(installed: String, expected: String)
    case serviceStopped(installedVersion: String)
    case ready(installedVersion: String)
    /// terminalRunning: the remote's own terminal (agterm-linux) serves its windows
    case terminalRunning
    /// terminalStopped: agterm-linux is installed and not running; the user starts agterm-server or waits for it
    case terminalStopped(installedServer: String?)
    case cannotServe(String)
    /// answered: a Windows host's agterm-win or agterm-server answered `version` through `agterm-sh.exe`; the connect
    /// checks the versions, since agterm-win installs, starts and replaces nothing there
    case answered

    /// init reads `RemoteHostState`'s facts for a distribution or a Linux container.
    public init(facts: RemoteHostState.Facts, label: String) {
        switch facts.running {
        case .terminal: self = .terminalRunning
        case .server(let version): self = .ready(installedVersion: version)
        case .cannotServe(let version):
            self = .cannotServe("\(label) runs agterm \(version ?? ""), which cannot serve a window; update agterm there or run agterm-server")
        case .nothing:
            if facts.terminalInstalled {
                self = .terminalStopped(installedServer: facts.installedServer)
            } else if let installed = facts.installedServer {
                self = .serviceStopped(installedVersion: installed)
            } else {
                self = .missingInstall
            }
        }
    }
}

public enum WSLServerEnsureAction: Equatable, Sendable {
    case connect
    case startServiceThenConnect
    case install(reason: String)
    case refuse(String)
    /// askVersion asks whether to replace a server whose version differs, as `ServerUpdatePolicy.ask` says (#333)
    case askVersion(ServerVersionQuestion)
    /// askTerminal asks whether to start agterm-server or wait for the installed agterm-linux (plan section 4)
    case askTerminal(serverInstalled: Bool)
    /// askInstall asks before installing where no server answers; only `server.updates`, an explicit install or the
    /// version question's Update install unasked (#622)
    case askInstall(ServerInstallQuestion)
}

/// ServerInstallQuestion asks Install or Cancel for a remote with no agterm-server that answers.
public struct ServerInstallQuestion: Equatable, Sendable {
    /// found is what the probe saw, as the notice names it: not installed, no answer, or would not start
    public let found: String
    public let expected: String

    public init(found: String, expected: String) {
        self.found = found
        self.expected = expected
    }

    public static let installID = "install"
    public static let cancelID = "cancel"

    public func dialog(label: String) -> AppDialog {
        AppDialog(caption: "agterm-server", title: L10n.t("server.install.title", ["place": label]),
                  message: L10n.t("server.install.message", ["place": label, "found": found, "version": expected]),
                  buttons: [ControlAskButton(id: Self.installID, label: L10n.t("server.install.install")), ControlAskButton(id: Self.cancelID, label: L10n.t("common.cancel"))],
                  defaultID: Self.installID, cancelID: Self.cancelID)
    }

    /// action reads the answer: Install installs, Cancel or a dialog closed unanswered leaves the window refused.
    public func action(_ answer: AppDialog.Answer) -> WSLServerEnsureAction {
        answer.buttonID == Self.installID ? .install(reason: L10n.t("server.installing", ["version": expected])) : .refuse(found)
    }
}

/// TerminalQuestion is section 4's ask for a remote with agterm-linux installed and not running.
public enum TerminalQuestion {
    public static let startID = "start"
    public static let waitID = "wait"
    /// wait bounds how long Wait polls for agterm-linux to answer.
    public static let wait: TimeInterval = 120

    public static func dialog(label: String) -> AppDialog {
        AppDialog(caption: "agterm-server", title: L10n.t("server.linux.title", ["place": label]),
                  message: L10n.t("server.linux.message", ["place": label]),
                  buttons: [ControlAskButton(id: startID, label: L10n.t("server.linux.start")), ControlAskButton(id: waitID, label: L10n.t("server.linux.wait"))],
                  defaultID: startID)
    }

    /// start reads the answer: true to start agterm-server, false to wait, nil when the dialog closed with no answer.
    public static func start(_ answer: AppDialog.Answer) -> Bool? {
        answer.buttonID.map { $0 == startID }
    }

    public static func waitingText(label: String, seconds: Int) -> String {
        L10n.t("server.linux.waiting", ["place": label, "seconds": "\(seconds)"])
    }
}

/// ServerVersionQuestion is a remote's agterm-server whose version differs from the shipped one, and what each answer does.
public struct ServerVersionQuestion: Equatable, Sendable {
    public let installed: String
    public let expected: String
    /// defaultUpdate is true where Update is the default answer, nil where there is none
    public let defaultUpdate: Bool?
    /// running is whether the installed server answers with its user service active
    public let running: Bool

    public init(installed: String, expected: String, defaultUpdate: Bool?, running: Bool) {
        self.installed = installed
        self.expected = expected
        self.defaultUpdate = defaultUpdate
        self.running = running
    }

    public var update: WSLServerEnsureAction {
        .install(reason: L10n.t("server.updating", ["installed": installed, "expected": expected]))
    }

    public var keep: WSLServerEnsureAction { running ? .connect : .startServiceThenConnect }

    public func action(update: Bool) -> WSLServerEnsureAction { update ? self.update : keep }

    public static let updateID = "update"
    public static let keepID = "keep"

    /// dialog asks what to do now, Update or Keep installed with the rules' default button, and what to do from now on, a
    /// radio list of the setting's values with Keep asking checked.
    public func dialog(label: String) -> AppDialog {
        let installedSuffix = ServerVersionDifference.suffix(installed), expectedSuffix = ServerVersionDifference.suffix(expected)
        let why = if defaultUpdate == true {
            L10n.t("server.version.older")
        } else if installedSuffix == expectedSuffix {
            L10n.t("server.version.newer")
        } else {
            L10n.t("server.version.builds", ["installed": installedSuffix.map { "-" + $0 } ?? L10n.t("server.version.noSuffix"),
                                             "expected": expectedSuffix.map { "-" + $0 } ?? L10n.t("server.version.noSuffix")])
        }
        var dialog = AppDialog(caption: "agterm-server", title: L10n.t("server.version.title", ["place": label]),
                               message: L10n.t("server.version.message", ["place": label, "installed": installed, "expected": expected])
                                   + " " + why + "\n\n" + L10n.t("server.version.fromNowOn"),
                               buttons: [ControlAskButton(id: Self.updateID, label: L10n.t("server.version.update")),
                                         ControlAskButton(id: Self.keepID, label: L10n.t("server.version.keep"))],
                               defaultID: defaultUpdate == true ? Self.updateID : nil, cancelID: Self.keepID)
        dialog.hasDefault = defaultUpdate == true
        dialog.choices = AskChoiceForm(choices: ServerUpdatePolicy.allCases.map { ControlAskChoice(id: $0.rawValue, label: Self.choiceTitle($0)) },
                                       checked: [ServerUpdatePolicy.ask.rawValue])
        return dialog
    }

    static func choiceTitle(_ policy: ServerUpdatePolicy) -> String {
        switch policy {
        case .ask: L10n.t("server.version.policy.ask")
        case .replace: L10n.t("server.version.policy.replace")
        case .older: L10n.t("server.version.policy.older")
        }
    }

    /// answer reads the dialog: update or keep, and the setting from now on; nil when it closed with no answer, which
    /// keeps the installed server and the setting.
    public static func answer(_ answer: AppDialog.Answer) -> (update: Bool, policy: ServerUpdatePolicy)? {
        guard let button = answer.buttonID else { return nil }
        return (button == updateID, answer.choice.flatMap(ServerUpdatePolicy.init(rawValue:)) ?? .ask)
    }
}

public enum WSLServerEnsure {
    /// The first wsl.exe call boots a stopped distribution, and its systemd user manager comes up after it, so a start or
    /// install that runs at once fails on the missing bus (#143). These bound the wait for it and the install's retries.
    public static let userManagerWait: TimeInterval = 30
    public static let busHiddenWait: TimeInterval = 5
    public static let installAttempts = 3

    /// waitsForUserManager is whether a probe `state`, `elapsed` seconds into the wait and `hiddenFor` seconds into a run
    /// of `busHidden` answers, is worth another probe.
    public static func waitsForUserManager(_ state: UserManagerState, elapsed: TimeInterval, hiddenFor: TimeInterval) -> Bool {
        switch state {
        case .ready, .unreachable: false
        case .busHidden: hiddenFor < busHiddenWait && elapsed < userManagerWait
        case .notRunning: elapsed < userManagerWait
        }
    }

    /// healedState reads `agterm-server heal-user-manager`'s exit: 0 the manager answers again, 3 none runs. Anything else
    /// leaves the bus hidden: 4 (systemd 249 has no reexec signal), or a server without the subcommand, upstream's or none.
    public static func healedState(exitCode: Int32) -> UserManagerState {
        switch exitCode {
        case 0: .ready
        case 3: .notRunning
        default: .busHidden
        }
    }

    public static func healingText(label: String) -> String {
        L10n.t("server.healing", ["place": label])
    }

    public static func waitingText(label: String, seconds: Int) -> String {
        L10n.t("server.waitingForManager", ["place": label, "seconds": "\(seconds)"])
    }

    public static func retryText(attempt: Int) -> String {
        L10n.t("server.retrying", ["attempt": "\(attempt)", "attempts": "\(installAttempts)"])
    }

    /// retriesInstall is whether an install that ended with `notice` gets another attempt: a failure offering the install
    /// again does, success and exit 4 (the bus is hidden, which only a restart of the distribution fixes) do not, and
    /// neither does any failure on a distribution wsl.exe cannot run.
    public static func retriesInstall(_ notice: NoticeBar.Message?, manager: UserManagerState) -> Bool {
        manager != .unreachable && notice?.actions.contains(.install) == true
    }

    /// installedDespiteFailure is whether a failed install still left `health` serving the version it installed, as
    /// v0.44.1's install.sh does: it checks the started server on the wrong socket and exits 1. An older server that still
    /// answers means the install did fail.
    public static func installedDespiteFailure(_ health: WSLServerHealth, installing version: String) -> Bool {
        health == .ready(installedVersion: version)
    }
    /// plan chooses the next step from a probe, the agterm release this agterm-win build ships for, and what the user chose
    /// for a server whose version differs. The decision is `RemoteHostState.action`'s, which `server probe` reports too.
    public static func plan(health: WSLServerHealth, expectedVersion: String, policy: ServerUpdatePolicy = .ask) -> WSLServerEnsureAction {
        let facts: RemoteHostState.Facts
        switch health {
        case .distributionUnreachable(let detail):
            return .refuse("WSL distribution is not reachable: \(detail)")
        case .versionUnknown(let detail):
            return .askInstall(ServerInstallQuestion(found: L10n.t("server.noAnswer", ["detail": detail]), expected: expectedVersion))
        case .cannotServe(let reason):
            return .refuse(reason)
        case .answered:
            return .connect
        case .missingInstall:
            facts = .init(running: .nothing, installedServer: nil, terminalInstalled: false)
        case .versionMismatch(let installed, _), .ready(let installed):
            facts = .init(running: .server(version: installed), installedServer: installed, terminalInstalled: false)
        case .serviceStopped(let installed):
            facts = .init(running: .nothing, installedServer: installed, terminalInstalled: false)
        case .terminalRunning:
            facts = .init(running: .terminal(version: ""), installedServer: nil, terminalInstalled: true)
        case .terminalStopped(let installed):
            facts = .init(running: .nothing, installedServer: installed, terminalInstalled: true)
        }
        switch RemoteHostState.action(facts, host: "", shipped: expectedVersion, policy: policy) {
        case .attach:
            return .connect
        case .install(let reason):
            guard facts.installedServer == nil else { return .install(reason: reason) }
            return .askInstall(ServerInstallQuestion(found: L10n.t("server.notInstalled"), expected: expectedVersion))
        case .startServer:
            return .startServiceThenConnect
        case .askVersion(let installed, let shipped, let defaultUpdate, let running):
            return .askVersion(ServerVersionQuestion(installed: installed, expected: shipped, defaultUpdate: defaultUpdate, running: running))
        case .startServerOrWait:
            return .askTerminal(serverInstalled: facts.installedServer != nil)
        case .refuse(let reason):
            return .refuse(reason)
        }
    }

    /// summarize builds a single line for the window notice before install starts.
    public static func summarize(action: WSLServerEnsureAction, label: String) -> String {
        switch action {
        case .connect:
            return L10n.t("server.checking", ["place": label])
        case .startServiceThenConnect:
            return L10n.t("server.starting", ["place": label])
        case .install(let reason):
            return "\(label): \(reason)"
        case .refuse(let reason):
            return "\(label): \(reason)"
        case .askVersion(let question):
            return L10n.t("server.differs", ["place": label, "installed": question.installed, "expected": question.expected])
        case .askTerminal:
            return L10n.t("server.linux.notRunning", ["place": label])
        case .askInstall(let question):
            return "\(label): \(question.found)"
        }
    }

    /// installOutcome maps `install.sh`'s exit to a user-visible result line.
    public static func installOutcome(exitCode: Int32, error: String?, label: String) -> String {
        if let error, !error.isEmpty {
            return "\(label): install failed — \(error)"
        }
        switch exitCode {
        case 0: return L10n.t("server.installed", ["place": label])
        case 3: return L10n.t("server.installedHooks", ["place": label])
        case 4: return L10n.t("server.installedBus", ["place": label])
        default: return "\(label): install exited \(exitCode). See agterm-win.log."
        }
    }

    /// installNotice is `installOutcome` as the notice bar shows it: an error offering the install again and the log, or for
    /// exit 4 a restart of the distribution, whose user manager then starts the enabled server.
    public static func installNotice(exitCode: Int32, error: String?, label: String, source: String) -> NoticeBar.Message {
        let text = installOutcome(exitCode: exitCode, error: error, label: label)
        guard error?.isEmpty == false || (exitCode != 0 && exitCode != 3) else { return NoticeBar.Message(source: source, text: text, severity: .info) }
        if exitCode == 4, error?.isEmpty != false {
            return NoticeBar.Message(source: source, text: text, severity: .error, actions: [.restartDistribution, .openLog])
        }
        return NoticeBar.Message(source: source, text: text, severity: .error, actions: [.install, .openLog])
    }
}
