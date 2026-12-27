import Foundation

/// HandOverClient is the program whose console Windows hands to agterm as its default terminal (#908).
public enum HandOverClient {
    /// isServer is whether `program` (a full path, `\` or `/`) is agterm-server, whose sign-in task's console must never be
    /// agterm's: an agterm that took it would also take the state the server is starting to serve (#948).
    public static func isServer(_ program: String) -> Bool {
        let name = program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? program
        return name.caseInsensitiveCompare("agterm-server.exe") == .orderedSame
    }
}
