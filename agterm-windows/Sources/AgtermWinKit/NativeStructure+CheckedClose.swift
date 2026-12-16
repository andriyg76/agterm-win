import Foundation
import agtermCore

/// `session.close --expect-companions` (umputun/agterm#1119, #627): the dispatcher parses and refuses as on a Mac; this
/// resolves the window and closes the local group in one step on the main actor, so a companion that joined after the
/// caller read `tree` refuses the close instead of being closed with it.
extension NativeStructure {
    public func closeSessionChecked(_ target: UUID, window: UUID, expectCompanions: Set<UUID>)
        -> Result<CheckedSessionClose, CheckedSessionClose.Refusal> {
        guard let host = checkedClose else { return .failure(.unsupported) }
        if host.remoteServers.contains(where: { NativeControl.remoteWindowID($0.name) == window }) { return .failure(.remoteSession) }
        guard window == host.windowID else { return .failure(.windowNotFound(window)) }
        let result = store.closeSessionChecked(target, expectCompanions: expectCompanions)
        if case .success = result { host.structureChanged(store, selectionMoved: false) }
        return result
    }
}
