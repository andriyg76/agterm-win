import Foundation
import agtermCore

extension NativeStructure {
    // NativeApp has routed the request to the window `--window` names, so only that window's own fields remain
    public func insertText(window _: String, target: InsertTarget, text: String) async -> ControlResponse {
        guard let interactions else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("insert")) }
        return await interactions.insertText(target, text: text)
    }
}
