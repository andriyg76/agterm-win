import agtermCore

/// The cmd and PowerShell command lines of agterm-server on Windows.
extension ServerShell {
    /// cmdArguments are cmd's words; zmx-win quotes each into the command line, and cmd /c and /k strip the quotes
    /// around a line that is not a program's name. A replay word cmd would expand (`%`) or cannot quote (`"`) starts
    /// the plain shell instead, as agterm-win's own replay does.
    func cmdArguments(_ program: Program) -> [String] {
        let prompt = WindowsShellPrompt.cmd
        switch program {
        case .loginShell: return [path, "/k", prompt]
        case .command(let line, wait: false): return [path, "/d", "/c", line]
        case .command(let line, wait: true): return [path, "/d", "/c", line + " & pause"]
        case .returning(let line): return [path, "/k", prompt + "&" + line]
        case .replay(let argv):
            guard !argv.contains(where: { $0.contains("%") || $0.contains("\"") }) else { return [path, "/k", prompt] }
            let special = Set(" \t&|<>^(),;=!")
            let run = argv.map { $0.isEmpty || $0.contains(where: special.contains) ? "\"\($0)\"" : $0 }.joined(separator: " ")
            return [path, "/k", prompt + "&" + run]
        }
    }

    /// powerShellArguments carry every script as `-EncodedCommand`, which no quoting can break.
    func powerShellArguments(_ program: Program) -> [String] {
        let shell = [path, "-NoLogo"]
        let prompt = WindowsShellPrompt.powerShell
        let holding = "\nWrite-Host -NoNewline 'Press any key to close'; [void][Console]::ReadKey($true)"
        let script: (exits: Bool, text: String) = switch program {
        case .loginShell: (false, prompt)
        case .command(let line, wait: false): (true, line)
        case .command(let line, wait: true): (true, line + holding)
        case .returning(let line): (false, prompt + "\n" + line)
        case .replay(let argv):
            (false, prompt + "\n& " + argv.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }.joined(separator: " "))
        }
        return shell + (script.exits ? [] : ["-NoExit"]) + ["-EncodedCommand", WindowsShellPrompt.encoded(script.text)]
    }
}

extension ServerShell {
    /// editorLine edits the file at `path` in a console editor as this shell runs a creation command: `%EDITOR%`, else Microsoft
    /// Edit, on Windows; `$VISUAL`, `$EDITOR`, else vim, elsewhere, through `sh` so an editor with arguments splits.
    func editorLine(_ path: String) -> String {
        let file = path.replacingOccurrences(of: "/", with: "\\")
        switch self {
        case .cmd:
            // a quote in `cmd /c`'s argument reaches cmd as \", so the file goes bare, `^`-escaped; a space in it splits
            // (`launchProfilesEditor` passes the short name)
            let bare = String(file.flatMap { "&|<>^()%!".contains($0) ? ["^", $0] : [$0] })
            return "if defined EDITOR (%EDITOR% \(bare)) else (edit \(bare))"
        case .powerShell:
            let quoted = "'" + file.replacingOccurrences(of: "'", with: "''") + "'"
            let expanded = quoted.replacingOccurrences(of: "`", with: "``").replacingOccurrences(of: "$", with: "`$")
            return #"if ($env:EDITOR) { Invoke-Expression "$env:EDITOR \#(expanded)" } else { edit \#(quoted) }"#
        case .zsh, .bash, .fish:
            let quoted = "'" + path.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
            return #"sh -c '${VISUAL:-${EDITOR:-vim}} "$1"' agterm-edit-profiles "# + quoted
        }
    }
}
