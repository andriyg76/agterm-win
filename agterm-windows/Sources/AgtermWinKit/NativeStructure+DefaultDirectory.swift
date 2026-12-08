import Foundation
import agtermCore

// `workspace.default-dir` against one window's store: a local window's folder is checked on this PC, a server
// window's is a path on that server, which only the server can check when a session starts there.
extension NativeStructure {
    public func setWorkspaceDefaultDirectory(_ target: String?, window: String?, directory: String?) -> ControlResponse {
        let resolution = store.resolveWorkspaceTarget(target ?? "active")
        guard case .resolved(let id) = resolution else {
            return failure(ControlResolve.errorMessage(noun: "workspace", target: target ?? "active", resolution: resolution))
        }
        if let directory {
            let local = store.remoteActions == nil
            // a server may be Linux or Windows, so its path may take either form
            let absolute = WorkspaceDefaultDirectory.isAbsolute(directory, windows: true)
                || !local && WorkspaceDefaultDirectory.isAbsolute(directory, windows: false)
            guard absolute else { return failure(WorkspaceDefaultDirectory.notAbsolute) }
            if local, !Self.isFolder(directory) { return failure(WorkspaceDefaultDirectory.notFolder) }
        }
        store.setDefaultDirectory(directory, forWorkspace: id)
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }
}
