import Foundation
import agtermCore

/// LaunchProfile is a program a new local session can start: a Windows shell, Git Bash, or a WSL distribution's login
/// shell. Upstream has no profiles, since macOS has one login shell; Windows has several, so agterm-win lists them.
public struct LaunchProfile: Equatable, Sendable {
    public let name: String
    public let commandLine: String

    public init(name: String, commandLine: String) {
        self.name = name
        self.commandLine = commandLine
    }
}

public enum LaunchProfiles {
    /// available lists what this machine can start, Windows PowerShell first as the default.
    /// `powerShell7` and `gitBash` are pwsh.exe's and Git for Windows' bash.exe's paths when installed.
    public static func available(wslDistributions: [String], powerShell7: String?, gitBash: String? = nil) -> [LaunchProfile] {
        var profiles = [LaunchProfile(name: "Windows PowerShell", commandLine: "powershell.exe -NoLogo")]
        if let powerShell7 { profiles.append(LaunchProfile(name: "PowerShell 7", commandLine: "\"\(powerShell7)\" -NoLogo")) }
        profiles.append(LaunchProfile(name: "Command Prompt", commandLine: "cmd.exe"))
        if let gitBash { profiles.append(LaunchProfile(name: "Git Bash", commandLine: "\"\(gitBash)\" --login -i")) }
        profiles += serverDistributions(wslDistributions).map {
            LaunchProfile(name: "WSL \($0)", commandLine: "wsl.exe -d \($0) --cd ~")
        }
        return profiles
    }

    /// serverDistributions are the distributions that can hold a shell and an agterm-server; Docker Desktop's hold neither.
    public static func serverDistributions(_ distributions: [String]) -> [String] {
        distributions.filter { !$0.hasPrefix("docker-desktop") }
    }

    /// named finds a profile by name, ignoring case, as `--profile` names one.
    public static func named(_ name: String, in profiles: [LaunchProfile]) -> LaunchProfile? {
        profiles.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Override is a `profiles.properties` line: a command line for a profile, nil to hide a detected one.
    public struct Override: Equatable, Sendable {
        public let name: String
        public let commandLine: String?
    }

    public static let fileName = "profiles.properties"

    /// path is the file in a resolved config directory, beside `keymap.conf` and `remote.properties`.
    public static func path(configDirectory: URL) -> URL { configDirectory.appendingPathComponent(fileName) }

    /// overrides reads `profiles.properties`: `name = command line` lines, `#` and `!` comment lines. The name ends at the
    /// first `=`, so it may hold spaces, and the blanks around either side are the format's, not the value's. An empty
    /// command hides a detected profile; the first line for a name, matched ignoring case, wins.
    public static func overrides(fromProperties text: String) -> (overrides: [Override], diagnostics: [KeymapDiagnostic]) {
        var overrides: [Override] = []
        var diagnostics: [KeymapDiagnostic] = []
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("!") else { continue }
            guard let equals = line.firstIndex(of: "=") else {
                diagnostics.append(KeymapDiagnostic(line: index + 1, message: "line has no '='; skipped"))
                continue
            }
            let name = line[..<equals].trimmingCharacters(in: .whitespaces)
            let command = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else {
                diagnostics.append(KeymapDiagnostic(line: index + 1, message: "line has no name; skipped"))
                continue
            }
            guard !overrides.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                diagnostics.append(KeymapDiagnostic(line: index + 1, message: "profile '\(name)' is already defined; line skipped"))
                continue
            }
            overrides.append(Override(name: name, commandLine: command.isEmpty ? nil : command))
        }
        return (overrides, diagnostics)
    }

    /// applying puts the file over what this launch detected: a detected profile keeps its place with the file's command
    /// line or leaves when hidden, and the file's other profiles follow in its order.
    public static func applying(_ overrides: [Override], to detected: [LaunchProfile]) -> [LaunchProfile] {
        func override(_ name: String) -> Override? { overrides.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        let kept = detected.compactMap { profile in
            guard let override = override(profile.name) else { return profile }
            return override.commandLine.map { LaunchProfile(name: profile.name, commandLine: $0) }
        }
        let added = overrides.filter { added in !detected.contains { $0.name.caseInsensitiveCompare(added.name) == .orderedSame } }
            .compactMap { added in added.commandLine.map { LaunchProfile(name: added.name, commandLine: $0) } }
        return kept + added
    }

    /// remotePrefix starts a profile command that names a `remotes.conf` record: `Work = remote:work`.
    public static let remotePrefix = "remote:"

    /// resolvingRemotes gives each `remote:NAME` profile its record's terminal command (`RemotesConf.terminalArgv`); a
    /// profile naming no usable record is dropped with a message.
    public static func resolvingRemotes(_ profiles: [LaunchProfile], conf: RemotesConf?) -> (profiles: [LaunchProfile], problems: [String]) {
        var problems: [String] = []
        let resolved = profiles.compactMap { profile -> LaunchProfile? in
            guard profile.commandLine.hasPrefix(remotePrefix) else { return profile }
            let name = String(profile.commandLine.dropFirst(remotePrefix.count)).trimmingCharacters(in: .whitespaces)
            guard let record = conf?.record(named: name) else {
                problems.append("profile '\(profile.name)' names remote '\(name)', which remotes.conf does not define; skipped")
                return nil
            }
            guard let argv = conf?.terminalArgv(record) else {
                problems.append("profile '\(profile.name)' names remote '\(name)', which is not an ssh, putty, wsl or docker record; skipped")
                return nil
            }
            return LaunchProfile(name: profile.name, commandLine: argv.map(WindowsCommandLine.quoted).joined(separator: " "))
        }
        return (resolved, problems)
    }

    /// template is a new file: the format, then what this launch detected, commented out.
    public static func template(detected: [LaunchProfile]) -> String {
        let header = """
        # profiles.properties: agterm-win's launch profiles, one `name = command line` per line.
        # agterm-win detects Windows PowerShell, PowerShell 7, Command Prompt, Git Bash and each WSL distribution at
        # every launch. A line here adds a profile, gives a detected one another command line, or hides it with an
        # empty command (`Command Prompt =`). `Work = remote:work` opens a terminal on remotes.conf's record work.
        # Detected now:

        """
        return header + detected.map { "# \($0.name) = \($0.commandLine)\n" }.joined()
    }

    /// unixShellNames are the shells agterm-server integrates on Linux, in the order a server lists them.
    public static let unixShellNames = ["bash": "Bash", "zsh": "Zsh", "fish": "Fish"]

    /// unixShells are the bash, zsh and fish `etcShells` lists that exist, one per program: paths resolving to one file
    /// (`/bin/bash` and `/usr/bin/bash` on a merged /usr) are one entry, the account shell's own path when it is one of them.
    public static func unixShells(etcShells: String, account: String, fileExists: (String) -> Bool,
                                  resolve: (String) -> String) -> [LaunchProfile] {
        let listed = etcShells.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") && fileExists($0) }
        return ["bash", "zsh", "fish"].compactMap { program in
            let paths = listed.filter { ($0 as NSString).lastPathComponent == program }
            guard let first = paths.first, let name = unixShellNames[program] else { return nil }
            let path = paths.contains(account) || paths.contains(where: { resolve($0) == resolve(account) }) && fileExists(account)
                ? account : first
            return LaunchProfile(name: name, commandLine: path + " -l")
        }
    }

    /// unixTemplate is a Linux server's new file: the format, then the shells it lists, commented out.
    public static func unixTemplate(detected: [LaunchProfile]) -> String {
        let header = """
        # profiles.properties: this agterm-server's launch profiles, one `name = command line` per line.
        # The server lists bash, zsh and fish from /etc/shells at every start; the account's shell is the default.
        # A line here adds a profile, gives a listed one another command line (run through the login shell),
        # or hides it with an empty command (`Fish =`). The menu reads this file at every open.
        # Try a command in a terminal first: when it exits, its session closes.
        # Listed now:

        """
        return header + detected.map { "# \($0.name) = \($0.commandLine)\n" }.joined()
    }

    /// distributions reads `wsl.exe --list --quiet`, one name a line: UTF-16LE by default, UTF-8 when the user sets
    /// WSL_UTF8=1, so the encoding comes from the bytes (wslListText).
    public static func distributions(fromWSLList data: Data) -> [String] {
        names(in: wslListText(data))
    }

    /// wslListText decodes a `wsl.exe --list` listing: a byte-order mark names the encoding; a NUL byte, which UTF-8 text
    /// never holds, or bytes that are not UTF-8 mean UTF-16LE; anything else is UTF-8.
    public static func wslListText(_ data: Data) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: bytes.dropFirst(3), as: UTF8.self) }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16LE(bytes.dropFirst(2)) }
        if !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) { return text }
        return utf16LE(bytes[...])
    }

    /// repairedRemotesConf is remotes.conf as it should have been seeded, when `text` is still exactly the file a build
    /// before wslListText seeded from a UTF-8 listing read as UTF-16LE (names like 「潤正牥搭」); nil for any other text,
    /// a file the user changed included.
    public static func repairedRemotesConf(_ text: String, wslList data: Data) -> String? {
        let misread = serverDistributions(names(in: utf16LE([UInt8](data)[...])))
        let read = serverDistributions(distributions(fromWSLList: data))
        let records = { (names: [String]) in names.map { RemotesConf.Record(name: $0, kind: .wsl, target: $0) } }
        guard !misread.isEmpty, misread != read, text == RemotesConf.template(records(misread)) else { return nil }
        return RemotesConf.template(records(read))
    }

    private static func utf16LE(_ bytes: ArraySlice<UInt8>) -> String {
        let units = stride(from: bytes.startIndex, to: bytes.endIndex - bytes.count % 2, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        return String(decoding: units, as: UTF16.self)
    }

    private static func names(in text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.filter { $0 != "\u{FEFF}" && $0 != "\0" } }
            .filter { !$0.isEmpty }
    }
}

public extension LaunchProfiles {
    /// powerShell7 is pwsh.exe on PATH, else in its machine-wide install.
    static func powerShell7(environment: [String: String], fileExists: (String) -> Bool) -> String? {
        let paths = (environment["PATH"] ?? "").split(separator: ";").map { "\($0)\\pwsh.exe" } + [#"C:\Program Files\PowerShell\7\pwsh.exe"#]
        return paths.first(where: fileExists)
    }

    /// gitBash is Git for Windows' bash.exe: beside the git.exe PATH finds (`cmd\git.exe` or `mingw64\bin\git.exe`), else
    /// in a machine or per-user install.
    static func gitBash(environment: [String: String], fileExists: (String) -> Bool) -> String? {
        let parent = { (folder: Substring, levels: Int) in folder.split(separator: "\\").dropLast(levels).joined(separator: "\\") }
        let besideGit = (environment["PATH"] ?? "").split(separator: ";")
            .filter { fileExists("\($0)\\git.exe") }
            .flatMap { ["\(parent($0, 1))\\bin\\bash.exe", "\(parent($0, 2))\\bin\\bash.exe"] }
        let installs = [environment["ProgramFiles"], environment["LOCALAPPDATA"].map { "\($0)\\Programs" }].compactMap { $0 }
            .map { "\($0)\\Git\\bin\\bash.exe" }
        return (besideGit + installs).first(where: fileExists)
    }

    /// running finds the profile whose program is `shell`, by file name ignoring case and `.exe`, so a host whose own
    /// shell is cmd or PowerShell can name the profile that starts it.
    static func running(_ shell: String, in profiles: [LaunchProfile]) -> LaunchProfile? {
        func program(_ path: String) -> String {
            var name = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { $0.lowercased() } ?? ""
            if name.hasSuffix(".exe") { name.removeLast(4) }
            return name
        }
        let wanted = program(shell)
        return profiles.first { WindowsCommandLine.split($0.commandLine).first.map(program) == wanted }
    }

    /// control is the list `version` reports, `defaultName` marked.
    static func control(_ profiles: [LaunchProfile], defaultName: String?) -> [ControlLaunchProfile] {
        profiles.map { ControlLaunchProfile(name: $0.name, default: $0.name == defaultName) }
    }
}
