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

        /// `program` is a copy installed elsewhere for every user (Program Files) or by a package manager (Scoop), which
        /// `install --here` set up for this user (#610); nil is the user's own copy in `.local\lib`.
        public init(profile: String, program: String? = nil) {
            let local = profile + #"\.local"#
            lib = program.map { $0.hasSuffix("\\") ? String($0.dropLast()) : $0 } ?? local + #"\lib\agterm-server"#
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

    /// startsAtLogon is whether install registers the server's logon start and starts it (#610): as `--autostart` or
    /// `--no-autostart` asks, else as before. An update keeps it while a logon start is there, so a user who turned it off
    /// keeps that. A first install starts it, unless agterm-win is installed for the user: whichever starts first serves the
    /// user's sessions, and a started server would take them from agterm (the owner's answer of 2026-12-27).
    public static func startsAtLogon(asked: Bool?, installedBefore: Bool, hasLogonStart: Bool, agtermWin: Bool) -> Bool {
        asked ?? (installedBefore ? hasLogonStart : !agtermWin)
    }

    /// startsServerNow is whether install starts the server when it is done. An update runs the same things as before it
    /// (28 Dec): a server that ran runs again, with start at sign-in off too, and one that did not run stays stopped, so
    /// start at sign-in only says what happens at the next sign-in. A first install starts it as start at sign-in says.
    public static func startsServerNow(installedBefore: Bool, ranBefore: Bool, startsAtLogon: Bool) -> Bool {
        installedBefore ? ranBefore : startsAtLogon
    }

    /// startsIconNow is whether install starts the notification-area icon in this session: a shown icon starts where the
    /// old version had none, and at an update only if it was running; its Run value brings it back at the next sign-in.
    public static func startsIconNow(shows: Bool, hadIcon: Bool, ranBefore: Bool) -> Bool {
        shows && (!hadIcon || ranBefore)
    }

    /// addsToPath is whether install puts .local\\bin on the user's Path: only a first install. An update leaves the Path as
    /// the user has it, so one who took it off keeps that (an update changes no setting the user has, 28 Dec).
    public static func addsToPath(installedBefore: Bool) -> Bool {
        !installedBefore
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

    /// runsImage is whether a process whose image is `path` runs `image`: the file itself, or the same file an installer set
    /// aside while it ran (an All users update renames the running exes before `install --here` looks for them). Scoop runs
    /// a copy through `apps\<app>\current`, a junction to the version's folder, and Windows names the process by the folder
    /// it resolved to, an older version's once `scoop update` relinks current: any version's exe of that app counts.
    public static func runsImage(_ path: String, _ image: String) -> Bool {
        let path = path.lowercased(), image = image.lowercased()
        if path == image || (path.hasPrefix(image) && isRetired(String(path.dropFirst(image.count)))) { return true }
        let parts = image.split(separator: "\\", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[parts.count - 2] == "current" else { return false }
        let app = parts.dropLast(2).joined(separator: "\\") + "\\", exe = "\\" + parts[parts.count - 1]
        guard path.count > app.count + exe.count, path.hasPrefix(app), path.hasSuffix(exe) else { return false }
        return !path.dropFirst(app.count).dropLast(exe.count).contains("\\")
    }

    /// isUnpacked is whether the running installer sits in the unpack directory beside `lib`, the only place it moves from.
    /// Foundation names the executable's directory with `/`.
    public static func isUnpacked(_ directory: String, layout: Layout) -> Bool {
        windowsPath(directory).lowercased() == (layout.lib + ".new").lowercased()
    }

    public static func windowsPath(_ path: String) -> String { path.replacingOccurrences(of: "/", with: "\\") }

    // MARK: a copy installed elsewhere (#610)

    /// programValue, under `pathMarkerKey`, names the folder of the copy `install --here` set up for this user. `start`,
    /// `autostart`, `uninstall` and the icon read it; `install` from `.local\lib\agterm-server.new` and `uninstall` clear it.
    public static let programValue = "Program"

    /// program is the copy a user's commands work with: the recorded folder while it still holds agterm-server.exe, else
    /// nil, the user's own `.local\lib\agterm-server`.
    public static func program(recorded: String?, exists: (String) -> Bool) -> String? {
        guard let recorded = recorded?.trimmingCharacters(in: .whitespacesAndNewlines), !recorded.isEmpty else { return nil }
        let folder = recorded.hasSuffix("\\") ? String(recorded.dropLast()) : recorded
        return exists(folder + #"\agterm-server.exe"#) ? folder : nil
    }

    /// registryString is the data of value `name` in what `reg query` printed (`    Name    REG_SZ    data`), nil when absent.
    public static func registryString(_ output: String, name: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.trimmingCharacters(in: .whitespaces)
            guard fields.lowercased().hasPrefix(name.lowercased() + " ") || fields.lowercased().hasPrefix(name.lowercased() + "\t"),
                  let type = fields.range(of: #"REG_(EXPAND_)?SZ"#, options: .regularExpression) else { continue }
            return fields[type.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    // MARK: agtermctl on Path (#610)

    /// pathMarkerKey records that install put `.local\bin` on the user's Path, so uninstall takes away only what it added.
    public static let pathMarkerKey = #"HKCU\Software\agterm-server-win"#
    public static let pathMarkerValue = "AddedToPath"

    /// pathKey is how Windows matches Path entries: case aside, spaces and a trailing backslash aside. `%VAR%` stays as written.
    static func pathKey(_ entry: Substring) -> String {
        entry.trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "\\"))
    }

    /// userPath is the user's `Path` with `folder` appended, nil when it already holds it.
    public static func userPath(_ path: String, adding folder: String) -> String? {
        let entries = path.split(separator: ";", omittingEmptySubsequences: true)
        if entries.contains(where: { pathKey($0) == pathKey(Substring(folder)) }) { return nil }
        return (entries.map(String.init) + [folder]).joined(separator: ";")
    }

    /// userPath is the user's `Path` without `folder`, every spelling of it, nil when it holds none.
    public static func userPath(_ path: String, removing folder: String) -> String? {
        let entries = path.split(separator: ";", omittingEmptySubsequences: true)
        let kept = entries.filter { pathKey($0) != pathKey(Substring(folder)) }
        return kept.count == entries.count ? nil : kept.joined(separator: ";")
    }

    /// shadowing is the agtermctl.exe a new shell or ssh login runs in place of `bin`'s: the first that `exists` finds in
    /// `entries`, the machine's then the user's Path, expanded, when it is not `bin`'s. nil when `bin`'s comes first.
    public static func shadowing(entries: [String], bin: String, exists: (String) -> Bool) -> String? {
        for entry in entries where !entry.trimmingCharacters(in: .whitespaces).isEmpty {
            if pathKey(Substring(entry)) == pathKey(Substring(bin)) { return nil }
            let candidate = entry.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\\")) + #"\agtermctl.exe"#
            if exists(candidate) { return candidate }
        }
        return nil
    }

    /// agtermWinCopies are where agterm-win's own agtermctl.exe sits for this user: its installer's folder (also winget's
    /// and Chocolatey's) and Scoop's. When one is there, agterm-win's agtermctl keeps the Path and the server's stays off it
    /// (the owner's rule of 2026-12-21): both come from one release, and agterm-win's installer already put its folder there.
    public static func agtermWinCopies(_ environment: [String: String]) -> [String] {
        var copies: [String] = []
        if let local = environment["LOCALAPPDATA"], !local.isEmpty { copies.append(local + #"\Programs\agterm\agtermctl.exe"#) }
        let scoop = environment["SCOOP"].flatMap { $0.isEmpty ? nil : $0 } ?? environment["USERPROFILE"].flatMap { $0.isEmpty ? nil : $0 + #"\scoop"# }
        if let scoop { copies.append(scoop + #"\apps\agterm-win\current\agtermctl.exe"#) }
        return copies
    }
}
