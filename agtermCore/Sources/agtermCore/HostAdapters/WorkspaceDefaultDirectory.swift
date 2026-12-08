import Foundation

/// WorkspaceDefaultDirectory is where a new session starts once its workspace has a default folder
/// (`workspace.default-dir`), and the texts every host shows about it. The root's folder is the window's, for its
/// top-level sessions. An explicit folder (`--cwd`, a duplicate's source) is never replaced.
public enum WorkspaceDefaultDirectory {
    /// resolve is the workspace's folder while it exists, else `fallback`, the host's Settings ▸ General folder.
    public static func resolve(workspace: String?, fallback: String, exists: (String) -> Bool) -> String {
        guard let workspace, !workspace.isEmpty, exists(workspace) else { return fallback }
        return workspace
    }

    /// remote is what a new session in a remote window asks its server for: the workspace's folder, which only the
    /// server can check, else `fallback`.
    public static func remote(workspace: String?, fallback: String?) -> String? {
        workspace?.isEmpty == false ? workspace : fallback
    }

    /// isAbsolute is whether `path` names a folder without a working directory to resolve it against: a drive or UNC
    /// path on Windows, else a POSIX path (a server window's).
    public static func isAbsolute(_ path: String, windows: Bool) -> Bool {
        guard windows else { return path.hasPrefix("/") }
        let chars = Array(path)
        if chars.count >= 3, chars[0].isASCII, chars[0].isLetter, chars[1] == ":", chars[2] == "\\" || chars[2] == "/" { return true }
        return path.hasPrefix("\\\\") || path.hasPrefix("//")
    }

    public static let notAbsolute = "workspace.default-dir: pass an absolute path"
    public static let blank = "workspace.default-dir: the folder is blank; pass a folder or clear the default"
    public static let notFolder = "workspace.default-dir: the folder does not exist"

    /// replacePrompt asks before a menu replaces a folder already set; `workspace` is nil for the window's own.
    public static func replacePrompt(workspace: String?, current: String, new: String) -> String {
        let owner = workspace.map { "“\($0)” starts new sessions" } ?? "This window starts new top-level sessions"
        return "\(owner) in \(current). Change it to \(new)?"
    }
}

extension ControlDispatcher {
    /// `workspace.default-dir` takes `set` with a folder or `clear` without one, refused before the host runs.
    func dispatchWorkspaceDefaultDir(_ request: ControlRequest) -> ControlResponse {
        let args = request.args
        let directory: String?
        switch args?.mode ?? "" {
        case "set":
            guard let raw = args?.cwd?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return ControlResponse(ok: false, error: WorkspaceDefaultDirectory.blank)
            }
            directory = raw
        case "clear":
            guard args?.cwd == nil else {
                return ControlResponse(ok: false, error: "workspace.default-dir clear takes no folder")
            }
            directory = nil
        default:
            return ControlResponse(ok: false, error: "invalid default-dir mode: \(args?.mode ?? "") (set|clear)")
        }
        return actions.setWorkspaceDefaultDirectory(request.target, window: args?.window, directory: directory)
    }
}

extension AppStore {
    /// setDefaultDirectory sets or clears (nil) a workspace's or the root's folder. A remote window keeps it on this
    /// host and saves it with its view state. No-op for an unknown id or an unchanged value; returns whether it changed.
    @discardableResult
    public func setDefaultDirectory(_ path: String?, forWorkspace id: UUID) -> Bool {
        let path = path?.isEmpty == true ? nil : path
        guard let index = workspaces.firstIndex(where: { $0.id == id }), workspaces[index].defaultDirectory != path else {
            return false
        }
        workspaces[index].defaultDirectory = path
        if let remoteActions {
            catalogWorkspaceDirectories[id] = path
            remoteActions.mirror.effects?.catalogViewStateChanged()
        } else {
            save()
        }
        scheduleTreeChanged()
        return true
    }

    /// defaultDirectory is the folder a new session in `workspaceID` starts in, nil when it has none.
    public func defaultDirectory(ofWorkspace workspaceID: UUID?) -> String? {
        workspaceID.flatMap { id in workspaces.first { $0.id == id }?.defaultDirectory }
    }
}

extension RemoteOperation {
    /// startingInWorkspaceDirectory gives a new session that names no folder its workspace's, which the server does not
    /// know. A folder the caller passed wins.
    @MainActor
    func startingInWorkspaceDirectory(of store: AppStore?) -> RemoteOperation {
        guard case .newSession(let workspace, let anchor, var shell) = self, shell.cwd == nil,
              let folder = store?.defaultDirectory(ofWorkspace: workspace) else { return self }
        shell.cwd = folder
        return .newSession(workspace: workspace, anchor: anchor, shell: shell)
    }
}
