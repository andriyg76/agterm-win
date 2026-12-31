import Foundation

/// JumpListTask is a task of agterm's taskbar and Start menu Jump List, as agterm-linux's Desktop Entry Actions and a
/// Mac's Dock menu offer them (#833). A task starts `agterm.exe --task <name>`; that process hands the name to the agterm
/// already serving the same state directory, which runs it as the matching command does, and ends.
public enum JumpListTask: String, CaseIterable, Sendable {
    case newSession = "new-session"
    case newWindow = "new-window"
    case quickTerminal = "quick-terminal"
    case dashboard
    case recentSessions = "recent-sessions"
    case attention

    /// flag names a task on agterm.exe's command line.
    public static let flag = "--task"

    /// copyDataTag marks a task handed over in WM_COPYDATA, so no other sender's data reads as one.
    public static let copyDataTag: UInt = 0x6A6C_7374  // "jlst"

    /// title is the task's Jump List label, the Mac Dock menu's and agterm-linux's wording.
    public var title: String {
        switch self {
        case .newSession: L10n.t("menu.command.newSession")
        case .newWindow: L10n.t("menu.command.newWindow")
        case .quickTerminal: L10n.t("menu.command.quickTerminal")
        case .dashboard: L10n.t("menu.command.dashboard")
        case .recentSessions: L10n.t("menu.jumpList.recentSessions")
        case .attention: L10n.t("menu.jumpList.attention")
        }
    }

    /// arguments is the command line tail the task's shell link passes.
    public var arguments: String { "\(Self.flag) \(rawValue)" }

    /// parse is the task a command line names, nil when it names none or an unknown one; what follows `--` is the
    /// command a window runs, never agterm's own flags.
    public static func parse(_ arguments: [String]) -> JumpListTask? {
        let own = Array(arguments.prefix { $0 != "--" })
        guard let index = own.firstIndex(of: flag), index + 1 < own.count else { return nil }
        return JumpListTask(rawValue: own[index + 1])
    }

    /// entries is the list `nt_set_jump_list` takes: a task's title, a tab and its arguments, a line each.
    public static var entries: String {
        allCases.map { "\($0.title)\t\($0.arguments)\n" }.joined()
    }

    /// windowName names the app message window of the agterm serving `stateDirectory`, so a task finds the instance that
    /// owns the same state, and an isolated test instance only its own.
    public static func windowName(stateDirectory: String) -> String {
        var path = stateDirectory.replacingOccurrences(of: "/", with: "\\").lowercased()
        while path.count > 3, path.hasSuffix("\\") { path.removeLast() }
        return "agterm-app \(path)"
    }
}
