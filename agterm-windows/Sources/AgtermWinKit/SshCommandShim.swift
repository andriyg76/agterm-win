import agtermCore

/// SshCommandShim reads what an unchanged upstream client sends over ssh (`RemoteSession`'s POSIX lines) and turns the
/// forms agterm sends into Windows programs; Win32-OpenSSH would otherwise run them through `cmd.exe`, which cannot.
/// Anything else is left to `cmd.exe /c` as sshd would run it, so the key keeps working for ordinary ssh use.
public enum SshCommandShim {
    public enum Plan: Equatable, Sendable {
        /// agtermctl runs the `agtermctl.exe` beside the shim with these arguments.
        case agtermctl([String])
        /// program runs `executable` with `arguments` after the `NAME=value` assignments; an empty value unsets NAME.
        case program(executable: String, arguments: [String], assignments: [String])
        case exit(Int32)
        /// passthrough hands the line to `cmd.exe /c` unchanged.
        case passthrough
    }

    /// The command zmx-win runs when the named daemon is absent: `RemoteSession.attachCommand`'s create-only guard.
    static let goneGuard = ["cmd.exe", "/d", "/c", "echo agterm: remote session is gone& exit /b 1"]

    public static func plan(_ line: String) -> Plan {
        guard let words = words(line) else { return .passthrough }
        if words == ["true"] { return .exit(0) }
        if words.count == 3, words[0] == "/bin/sh", words[1] == "-c" { return chain(words[2]) }
        if words.first == "/usr/bin/env" { return attach(Array(words.dropFirst())) }
        return .passthrough
    }

    /// chain reads `PATH=… && [exec] agtermctl …`, the shape of every `RemoteSession` agtermctl command; the PATH
    /// assignment names Mac and Linux directories, so the shim's own `agtermctl.exe` replaces it.
    static func chain(_ script: String) -> Plan {
        guard var words = words(script) else { return .passthrough }
        // a probe through a record or destination that carries its words as `{cmd}` (`RemoteCommands.invocation`)
        if words == ["true"] { return .exit(0) }
        if let first = words.first, isAssignment(first), words.dropFirst().first == "&&" { words.removeFirst(2) }
        if words.first == "exec" { words.removeFirst() }
        guard words.first == "agtermctl", !words.dropFirst().contains(where: isOperator) else { return .passthrough }
        return .agtermctl(Array(words.dropFirst()))
    }

    /// attach reads `ZMX_…= … <zmx> attach <daemon> /bin/sh -c <guard>`, with the daemon by its portable name, which
    /// is mapped back to this host's local one (a pane's or a server scratch's), and the POSIX guard swapped for a cmd one.
    static func attach(_ words: [String]) -> Plan {
        let assignments = Array(words.prefix(while: isAssignment))
        let rest = Array(words.dropFirst(assignments.count))
        guard rest.count == 6, rest[1] == "attach", rest[3] == "/bin/sh", rest[4] == "-c" else { return .passthrough }
        return .program(executable: rest[0], arguments: ["attach", localDaemon(rest[2])] + goneGuard, assignments: assignments)
    }

    static func localDaemon(_ name: String) -> String {
        ZmxSupport.hostDaemonName(name)
    }

    static func isAssignment(_ word: String) -> Bool {
        guard let split = word.firstIndex(of: "="), split != word.startIndex else { return false }
        return word[..<split].allSatisfy { $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    static func isOperator(_ word: String) -> Bool { ["&&", "||", ";", ";;", "|", "&", "<", ">", ">>", "<<", "(", ")"].contains(word) }

    /// words splits `line` as a POSIX shell does, without expansion; nil for an unterminated quote.
    public static func words(_ line: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var inWord = false
        var iterator = line.makeIterator()
        var previous: Character?
        while let character = iterator.next() {
            defer { previous = character }
            switch character {
            case " ", "\t", "\n":
                if inWord { words.append(current) }
                current = ""
                inWord = false
            case "'":
                inWord = true
                while true {
                    guard let next = iterator.next() else { return nil }
                    if next == "'" { break }
                    current.append(next)
                }
            case "\"":
                inWord = true
                while true {
                    guard let next = iterator.next() else { return nil }
                    if next == "\"" { break }
                    if next == "\\" {
                        guard let escaped = iterator.next() else { return nil }
                        if !"$`\"\\\n".contains(escaped) { current.append("\\") }
                        if escaped != "\n" { current.append(escaped) }
                    } else {
                        current.append(next)
                    }
                }
            case "\\":
                inWord = true
                guard let escaped = iterator.next() else { return nil }
                if escaped != "\n" { current.append(escaped) }
            case ";", "&", "|", "<", ">", "(", ")":
                // an unquoted operator is a word of its own, so `chain` sees `agtermctl x; del y` as more than agtermctl
                if inWord { words.append(current) }
                current = ""
                inWord = false
                if previous == character, let last = words.last, last == String(character) { words[words.count - 1].append(character) }
                else { words.append(String(character)) }
            default:
                inWord = true
                current.append(character)
            }
        }
        if inWord { words.append(current) }
        return words
    }

    /// commandLine is `argv` as one CreateProcess line, each word read back by the program's C runtime.
    /// formerShellNotice is what to tell the user when sshd's DefaultShell (`HKLM\SOFTWARE\OpenSSH`) still names the shim
    /// by its name before #630: that copy no longer ships, so sshd cannot start a session, and only an administrator can repoint it.
    public static func formerShellNotice(defaultShell: String?) -> String? {
        guard let defaultShell, defaultShell.lowercased().hasSuffix(#"\agterm-ssh.exe"#) else { return nil }
        let renamed = String(defaultShell.dropLast("agterm-ssh.exe".count)) + "agterm-sh.exe"
        return "sshd's DefaultShell names agterm-ssh.exe, which agterm-win no longer ships, so ssh logins to this PC fail; in an administrator PowerShell run "
            + "New-ItemProperty HKLM:\\SOFTWARE\\OpenSSH DefaultShell -Value \"\(renamed)\" -PropertyType String -Force"
    }

    public static func commandLine(_ argv: [String]) -> String {
        argv.map(WindowsCommandLine.quoted).joined(separator: " ")
    }
}
