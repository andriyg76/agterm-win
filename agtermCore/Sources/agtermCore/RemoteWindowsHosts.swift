import Foundation

/// RemoteWindowsHosts names the remotes a client's probe found to be Windows, which `RemoteSession` reaches with cmd lines
/// instead of `/bin/sh -c` (plan "Windows hosts without the shim").
public final class RemoteWindowsHosts: @unchecked Sendable {
    /// Target is what the lines address: the host's agterm-server, or its own agterm-win serving its windows.
    public enum Target: Equatable, Sendable {
        case server
        case terminal
    }

    public struct Reach: Equatable, Sendable {
        public let shell: RemoteHostProbe.Shell
        public let target: Target

        public init(shell: RemoteHostProbe.Shell, target: Target) {
            self.shell = shell
            self.target = target
        }
    }

    public static let current = RemoteWindowsHosts()

    private let lock = NSLock()
    private var reaches: [String: Reach] = [:]

    public init() {}

    public func reach(for host: String) -> Reach? {
        lock.lock()
        defer { lock.unlock() }
        return reaches[host]
    }

    /// set records `host`'s reach; nil forgets it, so the host is reached as a POSIX one again.
    public func set(_ reach: Reach?, for host: String) {
        lock.lock()
        defer { lock.unlock() }
        reaches[host] = reach
    }
}

/// RemoteWindowsLine builds the cmd lines for a Windows host. cmd cannot carry `%`, `"` or its operators in a `/c` line
/// through ssh and PowerShell alike, so agtermctl's words travel base64-encoded as a JSON array, never on stdin, which the
/// streams need.
public enum RemoteWindowsLine {
    public static let argvFlag = "--argv-base64"
    /// execCommand is agtermctl's hidden command that runs a program with this console, what `agterm-ssh.exe` does for an
    /// attach.
    public static let execCommand = "remote-exec"

    /// The command zmx-win runs when the named daemon is absent: the attach's create-only guard.
    static let goneGuard = ["cmd.exe", "/d", "/c", "echo agterm: remote session is gone& exit /b 1"]

    public static func line(_ target: RemoteWindowsHosts.Target, words: [String]) -> String {
        let agtermctl = target == .server ? ServerInstall.windowsServerAgtermctl : "agtermctl.exe"
        return agtermctl + " " + argvFlag + " " + Data((try? JSONEncoder().encode(words)) ?? Data("[]".utf8)).base64EncodedString()
    }

    /// expanded reads agtermctl's own arguments: `--argv-base64 WORDS` alone becomes those words, anything else is kept.
    public static func expanded(_ arguments: [String]) -> [String]? {
        guard arguments.count == 2, arguments[0] == argvFlag else { return arguments }
        guard let data = Data(base64Encoded: arguments[1]), let words = try? JSONDecoder().decode([String].self, from: data) else { return nil }
        return words
    }

    /// attachWords is the attach as agtermctl's `remote-exec`: the assignments, then zmx. The daemon keeps its portable
    /// name; `remote-exec` maps it to the host's local one, which only the host computes.
    static func attachWords(assignments: [String], zmx: String, daemon: String) -> [String] {
        [execCommand] + assignments.flatMap { ["--set", $0] } + ["--", zmx, "attach", daemon] + goneGuard
    }

    /// localAttach maps the daemon of a zmx `attach` in `argv` to this host's local name, as `agterm-ssh.exe` did.
    /// A scratch daemon maps too, or its attach finds no daemon and runs the gone guard.
    public static func localAttach(_ argv: [String]) -> [String] {
        guard argv.count > 2, argv[1] == "attach" else { return argv }
        var mapped = argv
        mapped[2] = ZmxSupport.hostDaemonName(argv[2])
        return mapped
    }
}
