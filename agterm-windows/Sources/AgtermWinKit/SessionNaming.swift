import Foundation
import agtermCore

/// SessionNaming names a local session in `Session.displayName`'s order: a name of the user's own, else the
/// program's title, else its working directory's last folder, else the profile it started from.
public enum SessionNaming {
    public static func displayName(customName: String?, title: String?, directory: String?, fallback: String) -> String {
        if let name = trimmed(customName) { return name }
        if let title = programTitle(title) { return title }
        if let folder = directory.flatMap(folderName) { return folder }
        return fallback
    }

    /// customName is what a rename keeps: the name without control characters, nil for a blank one, which restores
    /// the automatic name.
    public static func customName(_ name: String) -> String? { trimmed(TerminalText.sanitized(name)) }

    /// programTitle drops the console title ConPTY reports for a program that set none, its executable's path.
    public static func programTitle(_ title: String?) -> String? {
        guard let title = trimmed(title.map(TerminalText.sanitized)) else { return nil }
        return title.lowercased().hasSuffix(".exe") ? nil : title
    }

    /// directory is the path a shell reported (an OSC 7 `file://` URI, kitty's unencoded `kitty-shell-cwd://` one that
    /// fish sends, or a bare and possibly quoted path for OSC 9;9 and 1337), nil for an empty one.
    public static func directory(fromReported value: String) -> String? {
        var path = value.trimmingCharacters(in: .whitespaces)
        if path.count >= 2, path.hasPrefix("\""), path.hasSuffix("\"") { path = String(path.dropFirst().dropLast()) }
        for (scheme, encoded) in [("file://", true), ("kitty-shell-cwd://", false)] where path.lowercased().hasPrefix(scheme) {
            let rest = path.dropFirst(scheme.count)
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            path = String(rest[slash...])
            if encoded { path = path.removingPercentEncoding ?? path }
            if isDrivePath(path.dropFirst()) { path.removeFirst() }
            break
        }
        return path.isEmpty ? nil : path
    }

    /// folderName is the last folder of a Windows or Linux path; a root names itself, `C:` for a drive's.
    public static func folderName(_ path: String) -> String? {
        let parts = path.split(whereSeparator: { $0 == "\\" || $0 == "/" })
        guard let last = parts.last else { return path.isEmpty ? nil : "/" }
        return String(last)
    }

    private static func isDrivePath(_ path: Substring) -> Bool {
        let characters = Array(path.prefix(2))
        return characters.count == 2 && characters[0].isLetter && characters[1] == ":"
    }

    private static func trimmed(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

/// ShellIntegration makes a profile's shell report its working directory with OSC 9;9, the sequence ConPTY passes
/// through. Only a bare shell line is changed: one already given a command runs as written.
public enum ShellIntegration {
    public static func commandLine(_ commandLine: String) -> String {
        let (program, arguments) = split(commandLine)
        let name = program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map { $0.lowercased() } ?? ""
        switch name {
        case "powershell.exe", "powershell", "pwsh.exe", "pwsh":
            let plain = Set(["-nologo", "-noprofile"])
            guard arguments.allSatisfy({ plain.contains($0.lowercased()) }) else { return commandLine }
            return commandLine + " -NoExit -EncodedCommand " + encoded(powerShellPrompt)
        case "cmd.exe", "cmd":
            return arguments.isEmpty ? commandLine + " /k " + WindowsShellPrompt.cmd : commandLine
        default:
            return commandLine
        }
    }

    static let powerShellPrompt = WindowsShellPrompt.powerShell

    /// environment is `environment` with what a bash profile needs to report its folder, which bash takes from the
    /// environment, not its command line: Git Bash's PROMPT_COMMAND with CHERE_INVOKING, which keeps its login profile from
    /// changing to HOME, and a WSL login shell's PROMPT_COMMAND, carried across by WSLENV. A shell of another kind, or one
    /// given a program to run, starts with `environment` unchanged.
    /// Given `agtermctl` (Settings ▸ System, off by default), a WSL login shell also gets the pane's `AGTERM_*` and, as
    /// `AGTERMCTL`, the `agtermctl` agent hooks there call (#890): Linux's cannot reach this app's socket.
    public static func environment(for commandLine: String, merging environment: [String: String],
                                   agtermctl: String? = nil) -> [String: String] {
        let (program, arguments) = split(commandLine)
        let lowered = program.lowercased().replacingOccurrences(of: "/", with: "\\")
        let name = lowered.split(separator: "\\").last.map(String.init) ?? ""
        var result = environment
        // System32's bash.exe is WSL's older launcher, not a bash of its own
        let bash = ["bash.exe", "bash"].contains(name), launcher = lowered.contains("\\system32\\")
        if bash, !launcher, !arguments.contains("-c") {
            result["PROMPT_COMMAND"] = folderReport("cygpath")
            result["CHERE_INVOKING"] = "1"
            return result
        }
        let wsl = ["wsl.exe", "wsl"].contains(name) && !arguments.contains(where: { ["-e", "--exec", "--"].contains($0) })
        let key = environment.keys.first { $0.uppercased() == "WSLENV" } ?? "WSLENV"
        if let agtermctl, !agtermctl.isEmpty, wsl || (bash && launcher && !arguments.contains("-c")) {
            result["PROMPT_COMMAND"] = folderReport("wslpath")
            result["AGTERMCTL"] = agtermctl
            result[key] = wslShared(environment[key])
        } else if wsl {
            // Settings ▸ System's switch off: 0.50.1's WSL pane, which shares only its folder report
            result["PROMPT_COMMAND"] = folderReport("wslpath")
            result[key] = ([environment[key]].compactMap { $0 }.filter { !$0.isEmpty } + ["PROMPT_COMMAND/u"]).joined(separator: ":")
        }
        return result
    }

    /// wslPassed is what a WSL login shell is given from the pane: the socket keeps its Windows form (`/u`, no `/p`) for
    /// `agtermctl.exe`, which `AGTERMCTL/up` names by its WSL path.
    static let wslPassed = ["PROMPT_COMMAND/u", "AGTERM_ENABLED/u", "AGTERM_SESSION_ID/u", "AGTERM_WINDOW_ID/u",
                            "AGTERM_WORKSPACE_ID/u", "AGTERM_PANE/u", "AGTERM_PANE_ID/u", "AGTERM_SOCKET/u"]

    /// wslShared is `existing` WSLENV with these names in the form above, once each: an entry of the user's for one of them
    /// (the `setx` the guide once gave, with `/up`) is dropped, as is `AGTERM_STATE_DIR`, a Windows folder no Linux
    /// agterm should take for its own.
    static func wslShared(_ existing: String?) -> String {
        let passed = wslPassed + ["AGTERMCTL/up"]
        let owned = Set(passed.map(wslName) + ["AGTERM_STATE_DIR", "AGTERMCTL"])
        let kept = (existing ?? "").split(separator: ":").map(String.init).filter { !$0.isEmpty && !owned.contains(wslName($0)) }
        return (kept + passed).joined(separator: ":")
    }

    static func wslName(_ entry: String) -> String { String(entry.prefix { $0 != "/" }).uppercased() }

    /// folderReport prints the folder as OSC 9;9 in its Windows form, which `converter -w` gives.
    static func folderReport(_ converter: String) -> String {
        #"printf '\033]9;9;%s\033\\' "$(\#(converter) -w "$PWD")""#
    }

    static func encoded(_ script: String) -> String { WindowsShellPrompt.encoded(script) }

    /// commandLine(_:replaying:) starts the pane's shell running `argv`, back at its prompt once it ends: Re-run commands'
    /// replay. Nil for a shell `restoringShell` refuses, or an argv cmd would expand (`%`) or cannot quote (`"`); the pane
    /// then starts a plain shell.
    public static func commandLine(_ commandLine: String, replaying argv: [String]) -> String? {
        guard !argv.isEmpty, let shell = restoringShell(commandLine) else { return nil }
        switch shell {
        case .powerShell:
            let run = "& " + argv.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }.joined(separator: " ")
            return commandLine + " -NoExit -EncodedCommand " + encoded(powerShellPrompt + "\n" + run)
        case .bash:
            return commandLine + " -c " + WindowsCommandLine.quoted(CommandRestore.shellQuotedLine(argv) + "; exec bash --login -i")
        case .cmd:
            guard !argv.contains(where: { $0.contains("%") || $0.contains("\"") }) else { return nil }
            let special = Set(" \t&|<>^(),;=!")
            let run = argv.map { $0.isEmpty || $0.contains(where: special.contains) ? "\"\($0)\"" : $0 }.joined(separator: " ")
            return commandLine + cmdPrompt + run
        }
    }

    /// commandLine(_:running:) starts the pane's shell running `line` in its own syntax, back at its prompt once it ends:
    /// a `session.restore` pin, which the dispatcher keeps to one line. Nil for a shell `restoringShell` refuses or a blank line.
    public static func commandLine(_ commandLine: String, running line: String) -> String? {
        guard !line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let shell = restoringShell(commandLine) else { return nil }
        switch shell {
        case .powerShell: return commandLine + " -NoExit -EncodedCommand " + encoded(powerShellPrompt + "\n" + line)
        case .bash: return commandLine + " -c " + WindowsCommandLine.quoted(line + "\nexec bash --login -i")
        case .cmd: return commandLine + cmdPrompt + line
        }
    }

    private enum RestoringShell { case powerShell, bash, cmd }

    private static let cmdPrompt = " /k " + WindowsShellPrompt.cmd + "&"

    /// restoringShell is the shell a pane can start a program in: PowerShell with no options but -NoLogo/-NoProfile, a
    /// bash with only login and interactive flags, or a bare cmd. Not a profile given arguments of its own.
    private static func restoringShell(_ commandLine: String) -> RestoringShell? {
        let (program, arguments) = split(commandLine)
        switch WindowsRestore.name(program) {
        case "powershell", "pwsh":
            let plain = Set(["-nologo", "-noprofile"])
            return arguments.allSatisfy { plain.contains($0.lowercased()) } ? .powerShell : nil
        case "bash":
            // System32's bash.exe is WSL's launcher, whose Linux processes a Windows snapshot never shows
            let flags = Set(["-i", "-l", "--login"])
            let wsl = program.lowercased().replacingOccurrences(of: "/", with: "\\").contains("\\system32\\")
            return !wsl && arguments.allSatisfy { flags.contains($0) } ? .bash : nil
        case "cmd":
            return arguments.isEmpty ? .cmd : nil
        default:
            return nil
        }
    }

    /// commandLine(_:run:) is the pane's start for `run`, a plain shell where its shell cannot take it.
    public static func commandLine(_ commandLine: String, run: PaneRun?) -> String {
        let started: String? = switch run {
        case .replay(let argv)?: self.commandLine(commandLine, replaying: argv)
        case .line(let line)?: self.commandLine(commandLine, running: line)
        case nil: nil
        }
        return started ?? self.commandLine(commandLine)
    }

    private static func split(_ commandLine: String) -> (program: String, arguments: [String]) {
        if commandLine.hasPrefix("\"") {
            let body = commandLine.dropFirst()
            let program = body.prefix { $0 != "\"" }
            let rest = body.dropFirst(program.count + 1)
            return (String(program), rest.split(separator: " ").map(String.init))
        }
        let words = commandLine.split(separator: " ").map(String.init)
        return (words.first ?? "", Array(words.dropFirst()))
    }
}
