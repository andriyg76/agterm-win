import Foundation
import agtermCore

/// ZmxLaunch is the Windows side of macOS `ZmxLaunch`: whether a local pane starts under a zmx daemon named from its pane
/// identity, and the attach line it starts with. The profile command line, with its shell integration, is the create-only
/// payload, so a surviving daemon keeps the program it already runs.
public struct ZmxLaunch: Sendable {
    public let executablePath: String
    public let stateDirectory: String
    public let decision: RestoreLaunchDecision

    /// `requested` is the saved mode; Live falls back to fresh shells while `executablePath` cannot be configured.
    /// `modeKnown` false marks `requested` as a stand-in for a settings file that could not give it, so the launch reap
    /// ends nothing (umputun/agterm#1211).
    public init(executablePath: String, stateDirectory: String, requested: RestoreMode, modeKnown: Bool = true) {
        self.executablePath = executablePath
        self.stateDirectory = stateDirectory
        let reason = Self.unavailableReason(executablePath: executablePath, stateDirectory: stateDirectory)
        decision = requested.launchDecision(liveUnavailableReason: reason, modeKnown: modeKnown)
    }

    public var socketDirectory: String { ZmxSupport.socketDirectory(forStateDirectory: stateDirectory) }

    public struct Start: Equatable, Sendable {
        public let commandLine: String
        public let environment: [String: String]
        public let daemonName: String
    }

    /// start is how pane `paneIdentity` starts `commandLine`: through zmx while Live is active, nil for a plain start. A
    /// captured `argv` joins the create-only payload, so only a daemon that did not survive runs it again.
    /// `lead` opts the attach into explicit leadership, as a Mac's Live pane does.
    public func start(_ commandLine: String, paneIdentity: UUID, environment: [String: String], run: PaneRun? = nil,
                      lead: ZmxLeadAttachment? = nil) -> Start? {
        guard decision.active == .live,
              case .success(let configuration) = ZmxSupport.configuration(for: inputs(paneIdentity, environment, lead)) else { return nil }
        let pane = ShellIntegration.commandLine(commandLine, run: run)
        let line = ZmxSupport.attachCommand(configuration, replaying: nil, paneCommand: pane, denylist: [])
        return Start(commandLine: line, environment: configuration.environment, daemonName: configuration.daemonName)
    }

    private func inputs(_ paneIdentity: UUID, _ environment: [String: String], _ lead: ZmxLeadAttachment?) -> ZmxSupport.Inputs {
        ZmxSupport.Inputs(zmxExecutablePath: executablePath, passwordDatabaseShell: nil, resourcesDirectory: nil,
                          stateDirectory: stateDirectory, paneIdentity: paneIdentity, baseEnvironment: environment, inheritedZdotdir: nil,
                          lead: lead)
    }

    static func unavailableReason(executablePath: String, stateDirectory: String) -> String? {
        let probe = ZmxSupport.Inputs(zmxExecutablePath: executablePath, passwordDatabaseShell: nil, resourcesDirectory: nil,
                                      stateDirectory: stateDirectory, paneIdentity: UUID(), baseEnvironment: [:], inheritedZdotdir: nil)
        return switch ZmxSupport.configuration(for: probe) {
        case .success: nil
        case .failure(let rejection): rejection.message
        }
    }
}
