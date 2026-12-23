import Foundation

/// RemoteLogin tells which remotes' commands log in, and so may ask a confirming SSH agent (#864).
public enum RemoteLogin {
    /// local programs reach a distribution or a container of this PC with no login. A docker context or DOCKER_HOST that
    /// itself goes over ssh is not told apart, so its logins take no turns.
    private static let local: Set<String> = ["wsl", "docker", "podman", "nerdctl"]

    /// needed is whether a command starting with `program` logs in. A program it does not know, a wrapper script say, may run
    /// ssh, so it counts as one.
    public static func needed(program: String?) -> Bool {
        guard var name = program?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased() else { return true }
        if name.hasSuffix(".exe") { name.removeLast(4) }
        return !local.contains(name)
    }
}
