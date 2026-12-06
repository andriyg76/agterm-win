import Foundation

/// ServerWindowsInstall is the host-free part of `agterm-server-win install`, `install.sh`'s Windows counterpart:
/// where each file goes, the logon task, and the names a busy file is set aside under. The plan's "Windows deployment"
/// section owns the sequence.
public enum ServerWindowsInstall {
    public struct Layout: Equatable, Sendable {
        public let lib: String
        public let bin: String
        public let state: String

        public init(profile: String) {
            let local = profile + #"\.local"#
            lib = local + #"\lib\agterm-server"#
            bin = local + #"\bin"#
            state = local + #"\state\agterm-server"#
        }

        public var server: String { lib + #"\agterm-server-win.exe"# }
        public var agtermctl: String { lib + #"\agtermctl.exe"# }
    }

    public static let taskName = "agterm-server"
    /// binFiles are what `.local\bin` takes: the CLI, and the C++ runtime it loads from its own directory.
    public static let binFiles = ["agtermctl.exe", "msvcp140.dll"]

    /// serveArguments name the state directory, so a user-level `AGTERM_STATE_DIR` does not move the logon task's server.
    public static func serveArguments(_ layout: Layout) -> [String] { ["serve", "--state-dir", layout.state] }

    /// createTaskArguments register the logon task in the user's session, systemd's `enable`; `/Run` is its `start`.
    public static func createTaskArguments(_ layout: Layout, user: String) -> [String] {
        let command = "\"\(layout.server)\" " + serveArguments(layout).map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
        return ["/Create", "/F", "/TN", taskName, "/SC", "ONLOGON", "/RU", user, "/IT", "/TR", command]
    }

    /// retiredName is where a file still in use goes: Windows renames a running exe but does not delete it.
    public static func retiredName(_ path: String, stamp: String) -> String { "\(path).old-\(stamp)" }

    public static func isRetired(_ name: String) -> Bool { name.range(of: #"\.old-\d+$"#, options: .regularExpression) != nil }

    /// isUnpacked is whether the running installer sits in the unpack directory beside `lib`, the only place it moves from.
    /// Foundation names the executable's directory with `/`.
    public static func isUnpacked(_ directory: String, layout: Layout) -> Bool {
        windowsPath(directory).lowercased() == (layout.lib + ".new").lowercased()
    }

    public static func windowsPath(_ path: String) -> String { path.replacingOccurrences(of: "/", with: "\\") }
}
