import Foundation

/// ServerWindowsInstall is the host-free part of `agterm-server install`, `install.sh`'s Windows counterpart:
/// where each file goes, the logon task, and the names a busy file is set aside under. The plan's "Windows deployment"
/// section owns the sequence.
public enum ServerWindowsInstall {
    public struct Layout: Equatable, Sendable {
        public let lib: String
        public let bin: String
        /// state is agterm-win's own state directory (#637): one socket per user, served by whichever of the two takes it first.
        public let state: String
        /// legacyState is where a server before #637 kept its catalog and daemons, left on disk by the upgrade.
        public let legacyState: String

        public init(profile: String) {
            let local = profile + #"\.local"#
            lib = local + #"\lib\agterm-server"#
            bin = local + #"\bin"#
            state = local + #"\state\agterm-win"#
            legacyState = local + #"\state\agterm-server"#
        }

        public var server: String { lib + #"\agterm-server.exe"# }
        public var agtermctl: String { lib + #"\agtermctl.exe"# }
    }

    /// testHome is `AGTERM_SERVER_HOME`, a folder a test gives its server in place of the profile (#428). A server there is
    /// not the user's: install and start leave the logon task, the Run value and the agent hooks to the real one.
    public static func testHome(_ environment: [String: String]) -> String? {
        environment["AGTERM_SERVER_HOME"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// home holds the server's `.local`: the test home, else the profile.
    public static func home(_ environment: [String: String]) -> String? {
        testHome(environment) ?? environment["USERPROFILE"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// taskName is the account's own logon task: Task Scheduler's names are the machine's, and each account's server has
    /// one. `account` is `DOMAIN\user`, spelled `user@DOMAIN`: a task name takes `\` as a folder, and neither part may hold `@`.
    public static func taskName(account: String) -> String {
        let parts = account.split(separator: "\\", maxSplits: 1).map(String.init)
        return "agterm-server-" + (parts.count == 2 ? "\(parts[1])@\(parts[0])" : account)
    }
    /// sharedTaskName is the one task an install before #759 registered for whoever installed last.
    public static let sharedTaskName = "agterm-server"
    /// runValueName names the Run value, which is the user's own (HKCU).
    public static let runValueName = "agterm-server"
    /// binFiles are what `.local\bin` takes: the CLI, and the C++ runtime it loads from its own directory with the
    /// vcruntime DLLs that runtime imports.
    public static let binFiles = ["agtermctl.exe", "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"]

    /// serveArguments name the state directory, so a user-level `AGTERM_STATE_DIR` does not move the logon task's server.
    public static func serveArguments(_ layout: Layout) -> [String] { ["serve", "--state-dir", layout.state] }

    /// startCommand is the line the logon task or the Run value starts the server with: through Windows' console host with
    /// no window (`conhost.exe --headless`), so the server's console is never a new one, which Windows would hand to the
    /// default terminal application: with agterm as that, agterm would open by itself and take the state the server is
    /// starting to serve (#948). The server, its console's only program, then frees it and logs to its state directory.
    /// `systemRoot` is `%SystemRoot%`, spelled out: a Run value is not expanded.
    public static func startCommand(_ layout: Layout, systemRoot: String) -> String {
        "\"\(consoleHost(systemRoot: systemRoot))\" --headless \"\(layout.server)\" "
            + serveArguments(layout).map { $0.contains(" ") ? "\"\($0)\"" : $0 }.joined(separator: " ")
    }

    /// consoleHost is Windows' own console host.
    public static func consoleHost(systemRoot: String) -> String {
        let root = systemRoot.isEmpty ? #"C:\Windows"# : systemRoot
        return root + #"\System32\conhost.exe"#
    }

    /// createTaskArguments register the logon task in the user's session, systemd's `enable`; `/Run` is its `start`.
    public static func createTaskArguments(_ layout: Layout, account: String, systemRoot: String) -> [String] {
        ["/Create", "/F", "/TN", taskName(account: account), "/SC", "ONLOGON", "/RU", account, "/IT", "/TR",
         startCommand(layout, systemRoot: systemRoot)]
    }

    /// taskRunsAs is whether the task `schtasks /Query /XML` printed runs as this account: its `UserId` is `sid`, as Task
    /// Scheduler stores it, or `account` (`DOMAIN\user`), or its bare user name when the task names no domain.
    public static func taskRunsAs(account: String, sid: String, xml: String) -> Bool {
        guard let open = xml.range(of: "<UserId>"), let close = xml.range(of: "</UserId>", range: open.upperBound..<xml.endIndex) else {
            return false
        }
        let id = xml[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
        let bare = account.split(separator: "\\").last.map(String.init) ?? account
        let names = id.contains("\\") ? [sid, account] : [sid, bare]
        return names.contains { !$0.isEmpty && $0.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// account is the `DOMAIN\user` and SID `whoami /user /fo csv /nh` printed.
    public static func account(whoami output: String) -> (name: String, sid: String) {
        let fields = output.split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" \r\n")) }
        return fields.count == 2 ? (fields[0], fields[1]) : ("", "")
    }

    /// runKey holds the logon start of a user who may not register an ONLOGON task, which takes an administrator.
    public static let runKey = #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#

    public static func addRunValueArguments(_ layout: Layout, systemRoot: String) -> [String] {
        ["add", runKey, "/v", runValueName, "/t", "REG_SZ", "/d", startCommand(layout, systemRoot: systemRoot), "/f"]
    }

    public static let deleteRunValueArguments = ["delete", runKey, "/v", runValueName, "/f"]
    /// trayRunValueName is the tray icon's own logon start, the user's like the server's Run value (#948).
    public static let trayRunValueName = "agterm-server-tray"
    public static let deleteTrayRunValueArguments = ["delete", runKey, "/v", trayRunValueName, "/f"]
    /// trayExecutable is the tray icon's program beside agterm-server.exe.
    public static let trayExecutable = "agterm-server-tray.exe"

    public static func addTrayRunValueArguments(_ layout: Layout) -> [String] {
        ["add", runKey, "/v", trayRunValueName, "/t", "REG_SZ", "/d", "\"\(layout.lib)\\\(trayExecutable)\"", "/f"]
    }

    /// showsIcon is whether install starts the tray icon at logon: as `--icon` or `--no-icon` asks, else as before, so an
    /// update keeps a choice the user made. A first install of a build with the icon shows it; an install that had the icon
    /// keeps it while its Run value is there.
    public static func showsIcon(asked: Bool?, hadIcon: Bool, runValue: Bool) -> Bool {
        asked ?? (!hadIcon || runValue)
    }

    /// isInside is whether `path` is `folder` or under it, as Windows compares paths.
    public static func isInside(_ path: String, _ folder: String) -> Bool {
        let path = windowsPath(path).lowercased(), folder = windowsPath(folder).lowercased()
        let trimmed = folder.hasSuffix("\\") ? String(folder.dropLast()) : folder
        return path == trimmed || path.hasPrefix(trimmed + "\\")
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
