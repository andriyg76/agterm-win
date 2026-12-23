import AgtermWinKit
import agtermCore

extension ControlRequest {
    /// logLevel is the level of the line a control request leaves: a refusal is a warning, a change is `debug`, and a read,
    /// which a script or a viewer repeats, is `trace`.
    func logLevel(_ response: ControlResponse) -> LogLevel {
        // an older phone or viewer reports its presence to a host that takes none, again and again
        if cmd == .questionPresence { return .trace }
        guard response.ok else { return .warn }
        switch cmd {
        case .tree, .version, .eventsRead, .sessionText, .surfaceCursor, .quickText, .sessionOverlayText, .sessionOverlayResult, .windowList,
             .zmxList, .zmxTree, .zmxScreen, .zmxRelay, .restoreMode, .keymapList, .hooksList, .themeList, .remoteList, .recentList, .pickResult,
             .askResult, .msgRead, .sessionStatus, .sessionProgress, .sessionContext:
            return .trace
        default:
            return .debug
        }
    }
}
