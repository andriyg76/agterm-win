import Foundation
import agtermCore

/// SshLink is an `ssh://[user[;params]@]host[:port][/]` link (draft-ietf-secsh-scp-sftp-ssh-uri) that agterm opens as a new
/// session running ssh (#909), from Windows (agterm is the scheme's handler) or from a Ctrl+click in a pane. A link comes
/// from anywhere, a web page included, so `parse` keeps only a user, a host and a port it can hand to ssh as plain
/// arguments: nothing that reads as an option, needs quoting or reaches a shell. The connection parameters after `;`
/// (`fingerprint=`) are dropped, since ssh checks the host key itself.
public struct SshLink: Equatable, Sendable {
    public let user: String?
    public let host: String
    public let port: Int?

    public init(user: String?, host: String, port: Int?) {
        self.user = user
        self.host = host
        self.port = port
    }

    /// scheme is the URL scheme agterm registers for.
    public static let scheme = "ssh"

    /// maxLength bounds a link handed over from another process or clicked in a pane.
    public static let maxLength = 1024

    /// flag names the link Windows passes agterm.exe as the scheme's handler: `agterm.exe --url "%1"`.
    public static let flag = "--url"

    /// copyDataTag marks a link handed to the running agterm in WM_COPYDATA, so no other sender's data reads as one.
    public static let copyDataTag: UInt = 0x7373_686C  // "sshl"

    /// launched is the link a command line passes with `flag`, nil when it passes none; what follows `--` is the command a
    /// window runs, never agterm's own flags.
    public static func launched(_ arguments: [String]) -> String? {
        let own = Array(arguments.prefix { $0 != "--" })
        guard let index = own.firstIndex(of: flag), index + 1 < own.count else { return nil }
        return own[index + 1]
    }

    /// handlerCommand is the `shell\open\command` agterm registers for the scheme.
    public static func handlerCommand(executable: String) -> String { "\"\(executable)\" \(flag) \"%1\"" }

    /// parse is the link `raw` spells, nil for anything else or anything unsafe to pass to ssh.
    public static func parse(_ raw: String) -> SshLink? {
        let raw = raw.trimmingCharacters(in: .whitespaces)
        guard raw.count <= maxLength, raw.lowercased().hasPrefix("ssh://") else { return nil }
        var rest = String(raw.dropFirst(6))
        if rest.hasSuffix("/") { rest.removeLast() }
        guard !rest.isEmpty, !rest.contains(where: { "/?#".contains($0) }) else { return nil }
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            let info = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
            let name = info.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let decoded = name.removingPercentEncoding, isUser(decoded) else { return nil }
            user = decoded
        }
        var host: String, port: Int?
        if rest.hasPrefix("[") {
            guard let close = rest.firstIndex(of: "]") else { return nil }
            // a zone's `%` is spelled `%25` in a URI (RFC 6874); ssh takes it plain
            host = String(rest[rest.index(after: rest.startIndex)..<close]).replacingOccurrences(of: "%25", with: "%")
            let tail = rest[rest.index(after: close)...]
            guard isIPv6(host) else { return nil }
            if !tail.isEmpty {
                guard tail.hasPrefix(":"), let value = Self.port(String(tail.dropFirst())) else { return nil }
                port = value
            }
        } else {
            let parts = rest.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 2 else { return nil }
            host = String(parts[0])
            guard isHostName(host) else { return nil }
            if parts.count == 2 {
                guard let value = Self.port(String(parts[1])) else { return nil }
                port = value
            }
        }
        return SshLink(user: user, host: host, port: port)
    }

    /// arguments are ssh's arguments for the link: the port, the user and the host after `--`, so none reads as an option.
    /// `addKeys` keeps the key a login unlocks in the agent (`AddKeysToAgent`), so the next login does not ask.
    public func arguments(addKeys: Bool = false) -> [String] {
        var arguments: [String] = []
        if addKeys { arguments += ["-o", "AddKeysToAgent=yes"] }
        if let port { arguments += ["-p", String(port)] }
        if let user { arguments += ["-l", user] }
        return arguments + ["--", host]
    }

    /// title names the session the link opens: `user@host`, with the port when it is not ssh's.
    public var title: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return (user.map { "\($0)@" } ?? "") + host + (port.map { ":\($0)" } ?? "")
    }

    /// isUser allows a login name's usual characters, `@` for a `user@domain` login, and no leading `-`.
    static func isUser(_ value: String) -> Bool {
        guard let first = value.first, first != "-", value.count <= 256 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-@+".contains($0)) }
    }

    /// isHostName allows a DNS name or an IPv4 literal, with no leading `-`.
    static func isHostName(_ value: String) -> Bool {
        guard let first = value.first, first != "-", first != ".", value.count <= 253 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// isIPv6 allows the characters of an IPv6 literal, with a `%` zone; ssh itself rejects a malformed one.
    /// isIPv6 allows an IPv6 literal with at most one zone after a single `%`. The address part is hex digits, `:` and `.`;
    /// the zone is letters, digits, `.`, `_` and `-`, so no second `%` reaches cmd.exe, which would expand `%NAME%`.
    static func isIPv6(_ value: String) -> Bool {
        guard value.contains(":"), value.count <= 64 else { return false }
        let parts = value.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts[0].allSatisfy({ $0.isHexDigit || ":.".contains($0) }) else { return false }
        guard parts.count == 2 else { return true }
        return !parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    private static func port(_ text: String) -> Int? {
        guard !text.isEmpty, text.count <= 5, text.allSatisfy(\.isNumber), let value = Int(text), (1...65535).contains(value) else { return nil }
        return value
    }
}

/// SshRunner is where Settings ▸ SSH runs the ssh a link starts: Windows' own OpenSSH, a WSL distribution, a Docker
/// container, or a remote of `remotes.conf`, through the command agterm reaches it with. It is stored as `windows`,
/// `wsl:<distribution>`, `docker:<container>` or `remote:<name>`.
public enum SshRunner: Equatable, Sendable {
    case windows
    case wsl(String)
    case docker(String)
    case remote(String)

    public init?(stored: String?) {
        guard let stored, !stored.isEmpty, stored != "windows" else {
            self = .windows
            return
        }
        if stored.hasPrefix("wsl:"), case let name = String(stored.dropFirst(4)), Self.isName(name) {
            self = .wsl(name)
        } else if stored.hasPrefix("docker:"), case let name = String(stored.dropFirst(7)), Self.isName(name) {
            self = .docker(name)
        } else if stored.hasPrefix("remote:"), case let name = String(stored.dropFirst(7)), Self.isRemote(name) {
            self = .remote(name)
        } else {
            return nil
        }
    }

    /// stored is the setting's value; nil for Windows, the default.
    public var stored: String? {
        switch self {
        case .windows: nil
        case .wsl(let name): "wsl:\(name)"
        case .docker(let name): "docker:\(name)"
        case .remote(let name): "remote:\(name)"
        }
    }

    /// isName allows a WSL distribution's or a Docker container's name: letters, digits, `.`, `_` and `-`, no leading
    /// `-`, so it is one plain argument.
    public static func isName(_ value: String) -> Bool {
        guard let first = value.first, first != "-", value.count <= 128 else { return false }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// isRemote allows a `remotes.conf` name: no whitespace or control character; its command comes from the file.
    public static func isRemote(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && !value.contains { $0.isWhitespace || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
    }

    /// commandLine is the pane's command for `link`, nil for a remote `remotes` does not define; `ssh` is Windows'
    /// ssh.exe, which only `.windows` uses. Every link argument is checked plain, so only the ssh path needs quotes. WSL
    /// runs ssh with `-e`, through no shell; a remote runs it as its other interactive commands, with `{tty}` as `-t`.
    public func commandLine(for link: SshLink, ssh: String = "ssh.exe", addKeys: Bool = false,
                            remotes: RemoteCommands = RemoteCommands()) -> String? {
        let words = link.arguments(addKeys: addKeys)
        let arguments = words.joined(separator: " ")
        switch self {
        case .windows: return "\"\(ssh)\" \(arguments)"
        case .wsl(let name): return "wsl.exe -d \(name) -e ssh \(arguments)"
        case .docker(let name): return "docker exec -it \(name) ssh \(arguments)"
        case .remote(let name):
            guard let argv = remotes.invocation(for: name, ["ssh"] + words, interactive: true) else { return nil }
            return argv.map(WindowsCommandLine.quoted).joined(separator: " ")
        }
    }

    /// paneCommand is `commandLine` held open by cmd when ssh fails, since a Windows pane closes with its program and a
    /// refused or unreachable host would flash its error away; a clean logout still closes it. `cmd /c "… || pause"`
    /// drops the outer quotes and keeps any inside.
    public func paneCommand(for link: SshLink, ssh: String = "ssh.exe", addKeys: Bool = false,
                            remotes: RemoteCommands = RemoteCommands()) -> String? {
        guard let line = commandLine(for: link, ssh: ssh, addKeys: addKeys, remotes: remotes).flatMap(Self.cmdEscaped) else { return nil }
        return "cmd.exe /d /c \"\(line) || pause\""
    }

    /// cmdEscaped is `line` as cmd.exe passes it on: its metacharacters outside double quotes escaped with `^`; nil for a
    /// second `%`: cmd expands `%NAME%` even inside quotes, and one `%` alone (an IPv6 zone's) cannot form one. Only a
    /// remotes.conf invocation can carry metacharacters; a link's parts cannot.
    public static func cmdEscaped(_ line: String) -> String? {
        guard line.filter({ $0 == "%" }).count <= 1 else { return nil }
        var quoted = false, out = ""
        for character in line {
            if character == "\"" { quoted.toggle() }
            if !quoted, "&|<>()^".contains(character) { out.append("^") }
            out.append(character)
        }
        return out
    }

    /// label names the runner in Settings and in the log.
    public var label: String {
        switch self {
        case .windows: "Windows (OpenSSH)"
        case .wsl(let name): "WSL: \(name)"
        case .docker(let name): "Docker: \(name)"
        case .remote(let name): "Remote: \(name)"
        }
    }
}

/// SshTools holds the commands agterm runs around a link's ssh on Windows: installing the OpenSSH Client and enabling the
/// SSH agent, both elevated, and the agent's pipe it checks.
public enum SshTools {
    /// guide is agterm-win's page on ssh links, installing OpenSSH, keys and choosing an SSH agent.
    public static let guide = "https://agterm-win.gushuley.com/ssh"

    /// agentPipe is the named pipe Windows' ssh-agent, and agents standing in for it (1Password, gpg's), serve.
    public static let agentPipe = #"\\.\pipe\openssh-ssh-agent"#

    /// installClient is the elevated PowerShell command adding Windows' optional OpenSSH Client.
    public static let installClient = "Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0"

    /// enableAgent is the elevated PowerShell command starting the ssh-agent service, which Windows ships disabled.
    public static let enableAgent = "Set-Service -Name ssh-agent -StartupType Automatic; Start-Service -Name ssh-agent"

    /// createKeyCommand is the session command making a key and printing its public half with how to install it on a host.
    public static func createKeyCommand(keyPath: String) -> String {
        let keyPath = keyPath.replacingOccurrences(of: "'", with: "''")
        // ssh-keygen makes no folder, and a fresh Windows user has no .ssh yet
        let script = "$null = New-Item -ItemType Directory -Force -Path (Split-Path -Parent '\(keyPath)'); "
            + "ssh-keygen -t ed25519 -f '\(keyPath)'; if (Test-Path '\(keyPath).pub') { ssh-add '\(keyPath)'; "
            + "Write-Host ''; Write-Host 'Your public key; add this line to ~/.ssh/authorized_keys on each host:'; "
            + "Get-Content '\(keyPath).pub' }"
        return "powershell.exe -NoLogo -NoExit -Command \"\(script)\""
    }

    /// keyNames are the private key files ssh tries by default, in `%USERPROFILE%\.ssh`.
    public static let keyNames = ["id_ed25519", "id_ecdsa", "id_rsa", "id_ed25519_sk", "id_ecdsa_sk"]
}

/// SshLinkDialogs are the questions a link asks before its ssh starts.
public enum SshLinkDialogs {
    /// noClient asks what to do when Windows has no ssh.exe: install the OpenSSH Client, or run ssh elsewhere.
    public static func noClient(_ link: SshLink) -> AppDialog {
        AppDialog(title: "ssh is not installed",
                  message: "To open \(link.title), agterm needs ssh. Install Windows' OpenSSH Client (asks for administrator rights), "
                      + "or run ssh in a WSL distribution, a Docker container or a remote from Settings > SSH.",
                  buttons: [ControlAskButton(id: "install", label: "Install OpenSSH Client"),
                            ControlAskButton(id: "settings", label: "Run It Elsewhere…"),
                            ControlAskButton(id: "cancel", label: "Cancel")],
                  defaultID: "install", cancelID: "cancel",
                  links: [AppDialog.Link(label: "How to Install ssh", target: SshTools.guide + "#install")])
    }

    /// noAgent offers to start Windows' SSH agent, which keeps an unlocked key so logins stop asking.
    public static func noAgent() -> AppDialog {
        AppDialog(title: "Turn on the Windows SSH agent?",
                  message: "The SSH agent keeps your unlocked keys, so ssh logs in without asking for a password or passphrase every time. "
                      + "Windows ships it turned off; turning it on asks for administrator rights once.",
                  buttons: [ControlAskButton(id: "enable", label: "Turn On"), ControlAskButton(id: "skip", label: "Not Now")],
                  defaultID: "enable", cancelID: "skip", check: "Don't ask again",
                  links: [AppDialog.Link(label: "Which Agent to Use", target: SshTools.guide + "#agents")])
    }

    /// noKeys offers to put a key in the agent: the one in `.ssh` at the next login, or a new one when there is none.
    public static func noKeys(hasKey: Bool) -> AppDialog {
        let buttons = hasKey
            ? [ControlAskButton(id: "add", label: "Add My Key"), ControlAskButton(id: "skip", label: "Not Now")]
            : [ControlAskButton(id: "create", label: "Create a Key"), ControlAskButton(id: "skip", label: "Not Now")]
        let message = hasKey
            ? "The SSH agent holds no keys. Add your key, and the passphrase you type at this login is kept for the next ones."
            : "You have no SSH key yet. agterm can create one in a new session and show the line to add to the host's authorized_keys."
        return AppDialog(title: hasKey ? "Add your key to the SSH agent?" : "Create an SSH key?", message: message,
                         buttons: buttons, defaultID: hasKey ? "add" : "create", cancelID: "skip", check: "Don't ask again")
    }
}
