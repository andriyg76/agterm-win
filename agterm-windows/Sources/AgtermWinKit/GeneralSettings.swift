import Foundation
import agtermCore

/// GeneralSettings are Settings ▸ General: the macOS General choices that apply to agterm-win. The tab's agterm-server
/// check boxes are `NativeSettings.serverLaunch`.
public struct GeneralSettings: Codable, Equatable, Sendable {
    /// newSessionDirectory is an `AppSettings.NewSessionDirectory` raw value, as macOS stores it; nil is home.
    public var newSessionDirectory: String?
    /// newSessionCustomDirectory is the folder `custom` names; a missing one falls back to home.
    public var newSessionCustomDirectory: String?
    /// newSessionPlacement is an `AppSettings.NewSessionPlacement` raw value; nil is the end of the list.
    public var newSessionPlacement: String?
    /// confirmCloseSession asks before a menu, key or sidebar close ends a local session; `session.close` never asks.
    public var confirmCloseSession = false
    /// confirmQuit asks before closing a window ends local sessions, macOS's `AppSettings.confirmQuit`; nil asks, and
    /// the question's "Don't ask again" stores false.
    public var confirmQuit: Bool?
    /// undoClose keeps a closed session or workspace's terminals for `AppStore.pendingCloseGraceInterval`, so Reopen
    /// Closed Item brings them back, as macOS's `closeGraceUndoEnabled` does; on by default there too.
    public var undoClose = true
    /// rightClickPastes pastes on a right click, Shift+right click opening the menu; off keeps the menu, Windows'
    /// convention, where macOS agterm, which has no terminal menu, pastes.
    public var rightClickPastes = false
    /// scrollLines is how far a wheel notch scrolls, macOS's `mouse-scroll-multiplier`.
    public var scrollLines = GeneralSettings.defaultScrollLines
    /// restoreMode is how a restart brings sessions back, read once at launch as on macOS.
    public var restoreMode = RestoreMode.none
    /// flaggedViewLayout is a `FlaggedViewLayout` raw value, as macOS stores it; nil is flat.
    public var flaggedViewLayout: String?
    /// clipboardWrite is what a program setting the clipboard gets; allowed by default, as on macOS.
    public var clipboardWrite = ClipboardWriteMode.allow
    /// inheritGlobalGhosttyConfig folds `~/.config/ghostty/config` in under ghostty.conf; off by default, as on macOS.
    public var inheritGlobalGhosttyConfig: Bool?
    /// linkOpenMode is a `LinkOpenMode` raw value, as macOS stores it; nil is the browser.
    public var linkOpenMode: String?
    /// serverUpdates is what happens when a remote's agterm-server differs from the shipped one (#333); nil asks.
    public var serverUpdates: ServerUpdatePolicy?
    /// language is Settings ▸ Language's manifest tag; nil follows Windows. Windows opened after a change show it.
    public var language: String?
    /// workspaceRowClickExpands is macOS's Settings ▸ General ▸ Click a workspace row to expand or collapse; nil is on, as
    /// there. Off leaves folding to the chevron, the row's icon, a double click and the keyboard.
    public var workspaceRowClickExpands: Bool?
    /// logLevel is a `LogLevel` as the user wrote it, read at launch (`LogLevel.starting`) and kept through saves; nil is `warn`.
    public var logLevel: String?
    /// sshRunIn is where an `ssh://` link's ssh runs, an `SshRunner` as stored; nil is Windows' OpenSSH (#909).
    public var sshRunIn: String?
    /// webPagesShared true opens every --url, --html, remote and other host's page on the saved browser store; nil keeps
    /// each apart.
    public var webPagesShared: Bool?
    /// wslAgentTarget true gives a local WSL pane this app's `AGTERM_*` and agtermctl, so agents there report to it (#890);
    /// nil leaves them to agterm-server in WSL. An update never turns it on.
    public var wslAgentTarget: Bool?
    /// sshAgentOffers false stops a link from offering to turn on the SSH agent or add a key; nil offers.
    public var sshAgentOffers: Bool?
    /// pageZoom is the zoom every page shows at, as the Mac's htmlOverlayZoom; nil is actual size.
    public var pageZoom: Double?

    /// rowClickExpands reads `workspaceRowClickExpands`, on for nil.
    public var rowClickExpands: Bool { workspaceRowClickExpands ?? true }

    public var inheritsGlobalGhosttyConfig: Bool { inheritGlobalGhosttyConfig ?? false }

    public var asksBeforeQuit: Bool { confirmQuit ?? true }

    public var serverUpdatePolicy: ServerUpdatePolicy { serverUpdates ?? .ask }

    /// sshRunner reads `sshRunIn`, Windows for nil or a value it cannot read.
    public var sshRunner: SshRunner { SshRunner(stored: sshRunIn) ?? .windows }

    public var offersSshAgent: Bool { sshAgentOffers ?? true }

    public var effectiveLinkOpenMode: LinkOpenMode { linkOpenMode.flatMap(LinkOpenMode.init(rawValue:)) ?? .browser }

    public static let defaultScrollLines = 3
    public static let scrollLineRange = 1...10

    public init() {}

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        newSessionDirectory = try container.decodeIfPresent(String.self, forKey: .newSessionDirectory)
        newSessionCustomDirectory = try container.decodeIfPresent(String.self, forKey: .newSessionCustomDirectory)
        newSessionPlacement = try container.decodeIfPresent(String.self, forKey: .newSessionPlacement)
        confirmCloseSession = try container.decodeIfPresent(Bool.self, forKey: .confirmCloseSession) ?? false
        confirmQuit = try container.decodeIfPresent(Bool.self, forKey: .confirmQuit)
        undoClose = try container.decodeIfPresent(Bool.self, forKey: .undoClose) ?? true
        rightClickPastes = try container.decodeIfPresent(Bool.self, forKey: .rightClickPastes) ?? false
        let lines = try container.decodeIfPresent(Int.self, forKey: .scrollLines) ?? Self.defaultScrollLines
        scrollLines = Self.scrollLineRange.contains(lines) ? lines : Self.defaultScrollLines
        restoreMode = try container.decodeIfPresent(RestoreMode.self, forKey: .restoreMode) ?? .none
        flaggedViewLayout = try container.decodeIfPresent(String.self, forKey: .flaggedViewLayout)
        clipboardWrite = (try? container.decodeIfPresent(ClipboardWriteMode.self, forKey: .clipboardWrite)).flatMap { $0 } ?? .allow
        inheritGlobalGhosttyConfig = try container.decodeIfPresent(Bool.self, forKey: .inheritGlobalGhosttyConfig)
        linkOpenMode = try container.decodeIfPresent(String.self, forKey: .linkOpenMode)
        serverUpdates = (try? container.decodeIfPresent(ServerUpdatePolicy.self, forKey: .serverUpdates)).flatMap { $0 }
        language = (try? container.decodeIfPresent(String.self, forKey: .language)).flatMap { $0 }
        workspaceRowClickExpands = try container.decodeIfPresent(Bool.self, forKey: .workspaceRowClickExpands)
        logLevel = try? container.decodeIfPresent(String.self, forKey: .logLevel)
        sshRunIn = try? container.decodeIfPresent(String.self, forKey: .sshRunIn)
        sshAgentOffers = try? container.decodeIfPresent(Bool.self, forKey: .sshAgentOffers)
        webPagesShared = try? container.decodeIfPresent(Bool.self, forKey: .webPagesShared)
        wslAgentTarget = try? container.decodeIfPresent(Bool.self, forKey: .wslAgentTarget)
        pageZoom = try? container.decodeIfPresent(Double.self, forKey: .pageZoom)
    }

    public var flaggedLayout: FlaggedViewLayout {
        flaggedViewLayout.flatMap(FlaggedViewLayout.init(rawValue:)) ?? .flat
    }

    public var directory: AppSettings.NewSessionDirectory {
        newSessionDirectory.flatMap(AppSettings.NewSessionDirectory.init(rawValue:)) ?? .home
    }

    public var placement: AppSettings.NewSessionPlacement {
        newSessionPlacement.flatMap(AppSettings.NewSessionPlacement.init(rawValue:)) ?? .end
    }

    /// startDirectory is where a new session from the menu or a key starts: home, the selected session's folder, or the
    /// custom folder, each only while it exists, else home.
    public func startDirectory(current: String?, home: String, exists: (String) -> Bool) -> String {
        let wanted: String? = switch directory {
        case .home: nil
        case .currentSession: current
        case .custom: newSessionCustomDirectory
        }
        guard let wanted, !wanted.isEmpty, exists(wanted) else { return home }
        return wanted
    }

    /// insertionIndex is where a new session goes among `count` sessions: the end, or right after the selected one.
    public func insertionIndex(count: Int, selected: Int?) -> Int {
        guard placement == .afterCurrent, let selected, (0..<count).contains(selected) else { return count }
        return selected + 1
    }
}
