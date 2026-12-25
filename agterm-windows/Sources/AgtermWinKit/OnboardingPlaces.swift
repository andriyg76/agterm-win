import Foundation
import agtermCore

/// OnboardingPlaces is the onboarding's "Where do you work?" step: what agterm finds on this PC that agterm-server can run
/// on, read without contacting a host or waking a stopped WSL distribution.
public enum OnboardingPlaces {
    /// hasServer is whether the profile already works with a server: agterm opened a server window (`knownServers`, the
    /// window book's open and closed ones), or remotes.conf has a record the first launch would not have seeded, which
    /// writes only `wsl` ones.
    public static func hasServer(knownServers: [String], conf: RemotesConf) -> Bool {
        !knownServers.isEmpty || conf.records.contains { $0.kind != .wsl }
    }

    public enum Kind: Equatable, Sendable {
        case windows
        case wsl(running: Bool)
        case docker
        case ssh
    }

    /// Place is one row. `record` is the remotes.conf name the row installs through: an existing record's, or the one a
    /// tick adds. A row that is not `enabled` is shown for what it says and cannot be ticked.
    public struct Place: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var detail: String
        public var kind: Kind
        public var enabled: Bool
        public var record: String?
        /// existing is whether `record` is already in remotes.conf, so a tick adds nothing.
        public var existing: Bool

        public init(id: String, label: String, detail: String, kind: Kind, enabled: Bool = true, record: String? = nil,
                    existing: Bool = false) {
            self.id = id
            self.label = label
            self.detail = detail
            self.kind = kind
            self.enabled = enabled
            self.record = record
            self.existing = existing
        }
    }

    /// Docker is what asking the Docker CLI found.
    public enum Docker: Equatable, Sendable {
        /// absent: no docker.exe, so no row
        case absent
        case notRunning
        case timedOut
        /// windowsContainers: Docker Desktop serves Windows containers, where agterm-server cannot run
        case windowsContainers
        case containers([Container])
    }

    public struct Container: Equatable, Sendable {
        public var name: String
        public var image: String

        public init(name: String, image: String) {
            self.name = name
            self.image = image
        }
    }

    /// dockerFormat is the `docker ps --format` that `containers(fromPS:)` reads.
    public static let dockerFormat = "{{.Names}}\t{{.Image}}"

    public static func containers(fromPS output: String) -> [Container] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return Container(name: name, image: parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : "")
        }
    }

    /// places are the step's rows in order: Windows, WSL distributions, Docker, then ssh hosts. A distribution, container
    /// or host remotes.conf already names keeps that record's name. `serverVersions` are the agterm-server versions running
    /// distributions answered with.
    public static func places(distributions: [String], running: Set<String>, serverVersions: [String: String] = [:], docker: Docker,
                              sshHosts: [String], conf: RemotesConf) -> [Place] {
        var rows = [Place(id: "windows", label: "Windows", detail: "PowerShell, cmd, Git Bash. Always on", kind: .windows, enabled: false)]
        func existing(_ kind: RemotesConf.Kind, _ target: String) -> String? {
            conf.records.first { $0.kind == kind && $0.target == target && $0.on == nil }?.name
        }
        for name in distributions {
            let isRunning = running.contains(name)
            let record = existing(.wsl, name)
            let detail = if let version = serverVersions[name] {
                "WSL, running. agterm-server \(version) is installed"
            } else {
                "WSL\(isRunning ? ", running" : ""). agterm-server will be installed if it is missing"
            }
            rows.append(Place(id: "wsl:\(name)", label: name, detail: detail,
                              kind: .wsl(running: isRunning), record: record ?? name, existing: record != nil))
        }
        switch docker {
        case .absent: break
        case .notRunning:
            rows.append(Place(id: "docker", label: "Docker", detail: "Docker is not running. Start it to see its containers", kind: .docker, enabled: false))
        case .timedOut:
            rows.append(Place(id: "docker", label: "Docker", detail: "Docker did not answer in time", kind: .docker, enabled: false))
        case .windowsContainers:
            rows.append(Place(id: "docker", label: "Docker", detail: "Docker serves Windows containers; agterm-server needs Linux containers",
                              kind: .docker, enabled: false))
        case .containers(let containers):
            for container in containers {
                let record = existing(.docker, container.name)
                rows.append(Place(id: "docker:\(container.name)", label: container.name,
                                  detail: "Docker container, running. Reinstall after the container is recreated",
                                  kind: .docker, record: record ?? container.name, existing: record != nil))
            }
        }
        for host in sshHosts {
            let record = existing(.ssh, host)
            rows.append(Place(id: "ssh:\(host)", label: host, detail: "ssh, from your ssh config. Not contacted yet", kind: .ssh,
                              record: record ?? host, existing: record != nil))
        }
        return rows
    }

    /// setUpLine says in one line how installing agterm-server on `place` went: `agtermctl server install`'s exit code
    /// (0, or 3 and 4 for an install that answers after a restart), nil when it could not run or did not finish. An ssh
    /// host that would have asked for a password or to trust its key gets what to do instead, since the install never
    /// asks either.
    public static func setUpLine(_ place: Place, recordAdded: Bool, exitCode: Int32?, errors: String) -> String {
        if let exitCode, exitCode == 0 || exitCode == 3 || exitCode == 4 { return "\(place.label): agterm-server is installed" }
        let kept = recordAdded ? " Its remotes.conf record stays; try again in Session → Remote." : ""
        let lowered = errors.lowercased()
        if place.kind == .ssh, lowered.contains("host key verification failed") || lowered.contains("host key") && lowered.contains("not known") {
            return "\(place.label): its host key is not trusted yet. Run ssh \(place.label) in a session once and check the key, then set it up "
                + "in Session → Remote." + kept
        }
        if place.kind == .ssh, lowered.contains("permission denied") || lowered.contains("password") {
            return "\(place.label): ssh asked for a password, which setup does not type. Set up a key login (ssh-copy-id or an "
                + "authorized_keys entry), then set it up in Session → Remote." + kept
        }
        let reason = errors.split(whereSeparator: \.isNewline).last.map { String($0).replacingOccurrences(of: "Error: ", with: "") }
        return "\(place.label): setup failed" + (reason.map { " (\($0))" } ?? exitCode.map { " (exit \($0))" } ?? "") + "." + kept
    }

    /// record is the remotes.conf record a ticked row adds, nil for one that has its record already or adds none.
    public static func record(for place: Place) -> RemotesConf.Record? {
        guard !place.existing, let name = place.record else { return nil }
        switch place.kind {
        case .windows: return nil
        case .wsl: return RemotesConf.Record(name: name, kind: .wsl, target: place.label)
        case .docker: return RemotesConf.Record(name: name, kind: .docker, target: place.label)
        case .ssh: return RemotesConf.Record(name: name, kind: .ssh, target: place.label)
        }
    }
}

/// SshConfigHosts reads the `Host` names of an OpenSSH client config, following `Include`, without any network access:
/// names with a pattern (`*`, `?`, `!`) are left out, and so are `Match` blocks, whose hosts are not names.
public enum SshConfigHosts {
    /// maxDepth is OpenSSH's own limit on nested `Include`s.
    public static let maxDepth = 16

    /// hosts are `text`'s host names, then those of each file it includes, in order and without repeats. `base` is the
    /// folder a relative `Include` is read from (`~/.ssh` for a user's config); `read` returns a file's text, nil when
    /// missing; `expand` lists the files a path or pattern names, sorted, expanding `~` and globs as OpenSSH does.
    public static func hosts(_ text: String, base: String, read: (String) -> String?, expand: (String) -> [String]) -> [String] {
        var names: [String] = []
        var seen = Set<String>()
        var visited = Set<String>()
        collect(text, base: base, depth: 0, read: read, expand: expand, names: &names, seen: &seen, visited: &visited)
        return names
    }

    private static func collect(_ text: String, base: String, depth: Int, read: (String) -> String?, expand: (String) -> [String],
                                names: inout [String], seen: inout Set<String>, visited: inout Set<String>) {
        for line in text.split(whereSeparator: \.isNewline) {
            let words = self.words(String(line))
            guard let keyword = words.first?.lowercased() else { continue }
            switch keyword {
            case "host":
                for name in words.dropFirst() where !name.contains(where: { "*?!".contains($0) }) && seen.insert(name).inserted {
                    names.append(name)
                }
            case "include" where depth < maxDepth:
                for pattern in words.dropFirst() {
                    let path = isAbsolute(pattern) ? pattern : base + "/" + pattern
                    for file in expand(path) where visited.insert(file).inserted {
                        guard let included = read(file) else { continue }
                        collect(included, base: base, depth: depth + 1, read: read, expand: expand, names: &names, seen: &seen,
                                visited: &visited)
                    }
                }
            default: break
            }
        }
    }

    /// words splits a config line as OpenSSH does: a `keyword=value` or `keyword value`, words split by blanks, a quoted
    /// word kept whole, and a `#` starting a comment.
    static func words(_ line: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quoted = false
        var started = false
        for character in line {
            if quoted {
                if character == "\"" { quoted = false } else { current.append(character) }
                continue
            }
            switch character {
            case "\"":
                quoted = true
                started = true
            case "#" where !started && current.isEmpty:
                return words
            case " ", "\t":
                if started { words.append(current); current = ""; started = false }
            case "=" where words.isEmpty && started:
                words.append(current)
                current = ""
                started = false
            default:
                current.append(character)
                started = true
            }
        }
        if started { words.append(current) }
        return words
    }

    private static func isAbsolute(_ path: String) -> Bool {
        path.hasPrefix("/") || path.hasPrefix("\\") || path.hasPrefix("~") || (path.count > 1 && path.dropFirst().first == ":")
    }
}
