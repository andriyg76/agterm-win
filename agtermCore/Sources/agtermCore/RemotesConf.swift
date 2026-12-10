import Foundation
import TOMLDecoder

/// RemotesConf is agterm-win's `remotes.conf`: strict TOML, one `[remote.NAME]` table per server host in menu order, each
/// with exactly one type key whose value is its target, and `[defaults.TYPE]` tables that override a type's built-in
/// command parts. A built-in type's command is `program base [exec flags] args TARGET args_after`, then agterm's own
/// command as `{cmd}` (ssh, putty) or as words (docker, wsl); `cmd` is a whole command. `on` runs a docker record through
/// another record's ssh or putty transport.
public struct RemotesConf: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case wsl, ssh, putty, docker, cmd
    }

    /// Parts are a type's overridable command pieces: nil inherits, an empty list clears.
    public struct Parts: Equatable, Sendable {
        public var program: String?
        public var base: [String]?
        public var args: [String]?
        public var argsAfter: [String]?

        public init(program: String? = nil, base: [String]? = nil, args: [String]? = nil, argsAfter: [String]? = nil) {
            self.program = program
            self.base = base
            self.args = args
            self.argsAfter = argsAfter
        }

        /// over is `self` with `fallback` filling what it leaves unset.
        func over(_ fallback: Parts) -> Parts {
            Parts(program: program ?? fallback.program, base: base ?? fallback.base, args: args ?? fallback.args,
                  argsAfter: argsAfter ?? fallback.argsAfter)
        }
    }

    /// Create is how agterm builds a docker record's container when it is missing.
    public struct Create: Equatable, Sendable {
        public var image: String
        public var user: String?
        public var workdir: String?
        public var mounts: [String]
        public var ports: [String]
        public var env: [String]
        public var args: [String]

        public init(image: String, user: String? = nil, workdir: String? = nil, mounts: [String] = [], ports: [String] = [],
                    env: [String] = [], args: [String] = []) {
            self.image = image
            self.user = user
            self.workdir = workdir
            self.mounts = mounts
            self.ports = ports
            self.env = env
            self.args = args
        }
    }

    public struct Record: Equatable, Sendable {
        public var name: String
        public var kind: Kind
        public var target: String
        public var parts: Parts
        public var on: String?
        public var forward: [String]
        public var create: Create?
        public var line: Int

        public init(name: String, kind: Kind, target: String, parts: Parts = Parts(), on: String? = nil, forward: [String] = [],
                    create: Create? = nil, line: Int = 0) {
            self.name = name
            self.kind = kind
            self.target = target
            self.parts = parts
            self.on = on
            self.forward = forward
            self.create = create
            self.line = line
        }
    }

    public var records: [Record]
    public var defaults: [Kind: Parts]

    public init(records: [Record] = [], defaults: [Kind: Parts] = [:]) {
        self.records = records
        self.defaults = defaults
    }

    public static let builtin: [Kind: Parts] = [
        .ssh: Parts(program: "ssh", base: ["{tty}"], args: [], argsAfter: []),
        .putty: Parts(program: "plink", base: ["-batch", "{tty}", "-load"], args: [], argsAfter: []),
        .docker: Parts(program: "docker", base: ["exec", "-i", "{tty}"], args: [], argsAfter: []),
        .wsl: Parts(program: "wsl.exe", base: ["-d"], args: [], argsAfter: ["-e"]),
    ]

    /// resolved is `kind`'s parts in this file: `[defaults.KIND]` over the built-in ones.
    public func resolved(_ kind: Kind) -> Parts {
        (defaults[kind] ?? Parts()).over(Self.builtin[kind] ?? Parts())
    }

    public func record(named name: String) -> Record? {
        records.first { $0.name == name }
    }

    /// argv is the command `record` runs, with `{tty}` and `{cmd}` left for `RemoteCommands.invocation`, or why it has none.
    public func argv(_ record: Record) -> Result<[String], Refusal> {
        if let on = record.on {
            guard record.kind == .docker else { return .failure(.onNeedsDocker) }
            guard let host = self.record(named: on), host.on == nil, host.kind == .ssh || host.kind == .putty else {
                return .failure(.onNeedsTransport(on))
            }
            guard case .success(let outer) = argv(host) else { return .failure(.onNeedsTransport(on)) }
            var local = record
            local.on = nil
            guard case .success(let inner) = argv(local) else { return argv(local) }
            // the outer client joins its arguments into one line for the host's shell, so each inner word is quoted for it
            let quoted = inner.map { $0 == "{tty}" ? $0 : CommandRestore.shellQuotedLine([$0]) }
            return .success(Array(outer.dropLast()) + quoted + ["{cmd}"])
        }
        if record.kind == .cmd {
            guard let words = RemoteCommands.words(record.target) else { return .failure(.unclosedQuote) }
            guard !words.isEmpty else { return .failure(.noTarget) }
            return .success(words)
        }
        let parts = record.parts.over(resolved(record.kind))
        var argv = [parts.program ?? record.kind.rawValue] + (parts.base ?? [])
        if record.kind == .docker, let create = record.create {
            argv += (create.user.map { ["-u", $0] } ?? []) + (create.workdir.map { ["-w", $0] } ?? []) + create.env.flatMap { ["-e", $0] }
        }
        argv += (parts.args ?? []) + [record.target] + (parts.argsAfter ?? [])
        if record.kind == .ssh || record.kind == .putty { argv.append("{cmd}") }
        return .success(argv)
    }

    /// loginShell starts the account's login shell inside a container, which `docker exec` does not.
    static let loginShell = ["/bin/sh", "-c", #"s=$(getent passwd "$(id -u)" | cut -d: -f7); exec "${s:-/bin/sh}" -l"#]

    /// terminalArgv is a plain terminal on `record`'s target, what a launch profile's `remote:NAME` starts: its command with
    /// a tty and a login shell. nil for a `cmd` record, whose command agterm cannot read, or one that does not build.
    public func terminalArgv(_ record: Record) -> [String]? {
        if record.kind == .wsl {
            let parts = record.parts.over(resolved(.wsl))
            return [parts.program ?? "wsl.exe"] + (parts.base ?? []) + (parts.args ?? []) + [record.target]
        }
        guard record.kind != .cmd, case .success(let argv) = argv(record) else { return nil }
        let tty = argv.map { $0 == "{tty}" ? "-t" : $0 }
        switch record.kind {
        case .docker where record.on != nil: return tty.dropLast() + [CommandRestore.shellQuotedLine(Self.loginShell)]
        case .docker: return tty + Self.loginShell
        default: return tty.filter { $0 != "{cmd}" }
        }
    }

    public enum Refusal: Error, Equatable, CustomStringConvertible {
        case unclosedQuote, noTarget, onNeedsDocker, onNeedsTransport(String), noForwardTransport(Kind)

        public var description: String {
            switch self {
            case .unclosedQuote: "has a command with an unclosed quote"
            case .noTarget: "has an empty target"
            case .onNeedsDocker: "uses 'on', which only a docker record takes"
            case .onNeedsTransport(let name): "has on = '\(name)', which names no ssh or putty record"
            case .noForwardTransport(let kind):
                kind == .docker ? "sets forward without on; a container on this PC publishes ports with create.ports"
                    : "sets forward, which only ssh, putty and docker-on records take"
            }
        }
    }

    /// forwardArgv is the long-lived command that holds `record`'s `forward` tunnels: its ssh or putty transport (an `on`
    /// record's host) with `-N` and a `-L` per pair bound to this PC's loopback; nil when it has none.
    public func forwardArgv(_ record: Record) -> Result<[String], Refusal>? {
        guard !record.forward.isEmpty else { return nil }
        var transport = record
        if record.kind == .docker, let on = record.on {
            guard let host = self.record(named: on), host.on == nil, host.kind == .ssh || host.kind == .putty else {
                return .failure(.onNeedsTransport(on))
            }
            transport = host
        }
        guard transport.kind == .ssh || transport.kind == .putty else { return .failure(.noForwardTransport(record.kind)) }
        let parts = transport.parts.over(resolved(transport.kind))
        let tunnels = record.forward.flatMap { ["-L", Self.loopbackForward($0)] }
        let program = parts.program ?? transport.kind.rawValue
        if transport.kind == .ssh {
            return .success([program, "-N", "-o", "ExitOnForwardFailure=yes"] + (parts.args ?? []) + tunnels + [transport.target])
        }
        return .success([program, "-batch", "-N"] + (parts.args ?? []) + tunnels + ["-load", transport.target])
    }

    /// loopbackForward is a `LOCAL:REMOTE` or `LOCAL:HOST:REMOTE` pair as `-L`'s argument, listening on this PC's loopback.
    static func loopbackForward(_ pair: String) -> String {
        let fields = pair.split(separator: ":", omittingEmptySubsequences: false)
        return fields.count == 2 ? "127.0.0.1:\(fields[0]):localhost:\(fields[1])" : "127.0.0.1:\(pair)"
    }

    /// commands are the records as `RemoteCommands` entries, skipping and diagnosing any whose command cannot be built.
    public func commands() -> (commands: RemoteCommands, diagnostics: [KeymapDiagnostic]) {
        var entries: [RemoteCommands.Entry] = []
        var diagnostics: [KeymapDiagnostic] = []
        for record in records {
            switch (argv(record), forwardArgv(record)) {
            case (.failure(let refusal), _), (_, .failure(let refusal)?):
                diagnostics.append(KeymapDiagnostic(line: record.line, message: "remote '\(record.name)' \(refusal); skipped"))
            case (.success(let argv), let forward):
                entries.append(RemoteCommands.Entry(name: record.name, argv: argv, line: record.line, record: record,
                                                    forwardArgv: try? forward?.get()))
            }
        }
        return (RemoteCommands(entries: entries, conf: self), diagnostics)
    }
}

// MARK: - Reading

extension RemotesConf {
    private static let partKeys = ["program", "base", "args", "args_after"]

    /// parse reads `remotes.conf`. Text that is not TOML defines nothing and says why; a record or defaults table with an
    /// unknown key, a wrong value type or not exactly one type key is diagnosed and skipped alone.
    public static func parse(_ text: String) -> (conf: RemotesConf, diagnostics: [KeymapDiagnostic]) {
        let root: TOMLTable
        do {
            root = try TOMLTable(source: text)
        } catch {
            return (RemotesConf(), [KeymapDiagnostic(line: 0, message: "remotes.conf is not valid TOML: \(error)")])
        }
        var diagnostics: [KeymapDiagnostic] = []
        let lines = headerLines(text)
        for key in root.keys where key != "remote" && key != "defaults" {
            diagnostics.append(KeymapDiagnostic(line: 0, message: "unknown top-level key '\(key)'; only [remote.NAME] and [defaults.TYPE] are read"))
        }
        var conf = RemotesConf()
        if let defaults = try? root.table(forKey: "defaults") {
            for key in defaults.keys {
                let line = lines["defaults.\(key)"] ?? 0
                guard let kind = Kind(rawValue: key), kind != .cmd, let table = try? defaults.table(forKey: key) else {
                    diagnostics.append(KeymapDiagnostic(line: line, message: "[defaults.\(key)] names no type with defaults (wsl, ssh, putty, docker); skipped"))
                    continue
                }
                do {
                    try refuseUnknown(table, allowed: partKeys)
                    conf.defaults[kind] = try parts(table)
                } catch {
                    diagnostics.append(KeymapDiagnostic(line: line, message: "[defaults.\(key)] \(error); skipped"))
                }
            }
        }
        if root.contains(key: "remote") {
            guard let remotes = try? root.table(forKey: "remote") else {
                return (conf, diagnostics + [KeymapDiagnostic(line: 0, message: "'remote' must be [remote.NAME] tables")])
            }
            let names = remotes.keys.sorted { (lines["remote.\($0)"] ?? .max, $0) < (lines["remote.\($1)"] ?? .max, $1) }
            for name in names {
                let line = lines["remote.\(name)"] ?? 0
                guard RemoteSession.isHost(name) else {
                    diagnostics.append(KeymapDiagnostic(line: line, message: "'\(name)' is not a usable remote name; skipped"))
                    continue
                }
                do {
                    let table = try remotes.table(forKey: name)
                    conf.records.append(try record(name: name, table: table, line: line))
                } catch {
                    diagnostics.append(KeymapDiagnostic(line: line, message: "remote '\(name)' \(error); skipped"))
                }
            }
        }
        return (conf, diagnostics)
    }

    private struct Problem: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func record(name: String, table: TOMLTable, line: Int) throws -> Record {
        let typeKeys = Kind.allCases.map(\.rawValue)
        try refuseUnknown(table, allowed: typeKeys + partKeys + ["on", "forward", "create"])
        let present = typeKeys.filter { table.contains(key: $0) }
        guard present.count == 1, let kind = Kind(rawValue: present[0]) else {
            throw Problem(present.isEmpty ? "has no type key (\(typeKeys.joined(separator: ", ")))"
                                          : "has more than one type key (\(present.joined(separator: ", ")))")
        }
        let target = try string(table, kind.rawValue)
        guard !target.isEmpty else { throw Problem("has an empty \(kind.rawValue)") }
        let parts = try parts(table)
        if kind == .cmd, parts != Parts() { throw Problem("sets \(partKeys.joined(separator: "/")), which a cmd record does not take") }
        let on = table.contains(key: "on") ? try string(table, "on") : nil
        let forward = try list(table, "forward") ?? []
        for pair in forward where !isForward(pair) { throw Problem("has forward '\(pair)', which is not LOCAL:REMOTE ports") }
        if !forward.isEmpty, !(kind == .ssh || kind == .putty || (kind == .docker && table.contains(key: "on"))) {
            throw Problem(Refusal.noForwardTransport(kind).description)
        }
        var create: Create?
        if table.contains(key: "create") {
            guard kind == .docker else { throw Problem("sets create, which only a docker record takes") }
            create = try self.create(try table.table(forKey: "create"))
        }
        return Record(name: name, kind: kind, target: target, parts: parts, on: on, forward: forward, create: create, line: line)
    }

    private static func create(_ table: TOMLTable) throws -> Create {
        try refuseUnknown(table, allowed: ["image", "user", "workdir", "mounts", "ports", "env", "args"], prefix: "create.")
        guard table.contains(key: "image") else { throw Problem("sets create without create.image") }
        let ports = try list(table, "ports") ?? []
        for pair in ports where !isForward(pair) { throw Problem("has create.ports '\(pair)', which is not HOST:CONTAINER ports") }
        return Create(image: try string(table, "image"), user: table.contains(key: "user") ? try string(table, "user") : nil,
                      workdir: table.contains(key: "workdir") ? try string(table, "workdir") : nil,
                      mounts: try list(table, "mounts") ?? [], ports: ports, env: try list(table, "env") ?? [],
                      args: try words(table, "args") ?? [])
    }

    private static func parts(_ table: TOMLTable) throws -> Parts {
        Parts(program: table.contains(key: "program") ? try string(table, "program") : nil, base: try words(table, "base"),
              args: try words(table, "args"), argsAfter: try words(table, "args_after"))
    }

    private static func refuseUnknown(_ table: TOMLTable, allowed: [String], prefix: String = "") throws {
        if let unknown = table.keys.first(where: { !allowed.contains($0) }) { throw Problem("has unknown key '\(prefix)\(unknown)'") }
    }

    private static func string(_ table: TOMLTable, _ key: String) throws -> String {
        do { return try table.string(forKey: key) } catch { throw Problem("needs a string for '\(key)'") }
    }

    /// list is a key's array of strings, nil when absent.
    private static func list(_ table: TOMLTable, _ key: String) throws -> [String]? {
        guard table.contains(key: key) else { return nil }
        guard let array = try? table.array(forKey: key) else { throw Problem("needs a list of strings for '\(key)'") }
        return try (0..<array.count).map { index in
            do { return try array.string(atIndex: index) } catch { throw Problem("needs a list of strings for '\(key)'") }
        }
    }

    /// words is a key's command words: a string split at unquoted whitespace, or a list taken as written.
    private static func words(_ table: TOMLTable, _ key: String) throws -> [String]? {
        guard table.contains(key: key) else { return nil }
        if let text = try? table.string(forKey: key) {
            guard let words = RemoteCommands.words(text) else { throw Problem("has an unclosed quote in '\(key)'") }
            return words
        }
        return try list(table, key)
    }

    /// isForward is `LOCAL:REMOTE` or `LOCAL:HOST:REMOTE` with ports in range.
    static func isForward(_ text: String) -> Bool {
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2 || fields.count == 3, let first = fields.first, let last = fields.last else { return false }
        let port = { (field: Substring) in field.allSatisfy(\.isASCII) && Int(field).map { (1...65535).contains($0) } == true }
        return port(first) && port(last) && (fields.count == 2 || !fields[1].isEmpty)
    }

    /// headerLines finds the line each `[remote.NAME]` and `[defaults.TYPE]` header is on, for ordering and diagnostics.
    private static func headerLines(_ text: String) -> [String: Int] {
        var lines: [String: Int] = [:]
        let physical = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for (index, raw) in physical.enumerated() {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if let hash = line.firstIndex(of: "#"), !line[..<hash].contains("\"") && !line[..<hash].contains("'") {
                line = String(line[..<hash]).trimmingCharacters(in: .whitespaces)
            }
            guard line.hasPrefix("["), !line.hasPrefix("[["), line.hasSuffix("]") else { continue }
            let inner = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
            guard let dot = inner.firstIndex(of: ".") else { continue }
            let table = inner[..<dot].trimmingCharacters(in: .whitespaces)
            var name = inner[inner.index(after: dot)...].trimmingCharacters(in: .whitespaces)
            if name.count >= 2, let first = name.first, first == "\"" || first == "'", name.last == first {
                name = String(name.dropFirst().dropLast())
                if first == "\"" { name = name.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\") }
            }
            let key = "\(table).\(name)"
            if lines[key] == nil { lines[key] = index + 1 }
        }
        return lines
    }
}

// MARK: - Writing

extension RemotesConf {
    static let header = """
    # remotes.conf: the server hosts agterm reaches (agterm-server, or a Mac in Live sessions mode), in menu order.
    # [remote.NAME] takes one type key whose value is the target:
    #   wsl = 'DISTRO'   ssh = 'HOST'   putty = 'SAVED_SESSION'   docker = 'CONTAINER'   cmd = 'WHOLE COMMAND'
    # A type's command is: program base args TARGET args_after. Set any of them on a record, or for every record of a
    # type in [defaults.TYPE]; '' clears one. Ports, keys and jump hosts belong in ~/.ssh/config or the PuTTY session.
    # Single quotes keep Windows backslashes as written. agterm adds a record here only when you add a remote.

    """

    /// section is `record` as a `[remote.NAME]` table.
    public static func section(_ record: Record) -> String {
        var lines = ["[remote.\(key(record.name))]", "\(record.kind.rawValue) = \(string(record.target))"]
        if let on = record.on { lines.append("on = \(string(on))") }
        if let program = record.parts.program { lines.append("program = \(string(program))") }
        for (name, value) in [("base", record.parts.base), ("args", record.parts.args), ("args_after", record.parts.argsAfter)] {
            if let value { lines.append("\(name) = \(list(value))") }
        }
        if !record.forward.isEmpty { lines.append("forward = \(list(record.forward))") }
        if let create = record.create {
            lines.append("create.image = \(string(create.image))")
            if let user = create.user { lines.append("create.user = \(string(user))") }
            if let workdir = create.workdir { lines.append("create.workdir = \(string(workdir))") }
            for (name, value) in [("mounts", create.mounts), ("ports", create.ports), ("env", create.env), ("args", create.args)] where !value.isEmpty {
                lines.append("create.\(name) = \(list(value))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// template is a new `remotes.conf`: the format in a comment header, then a table per record.
    public static func template(_ records: [Record]) -> String {
        header + records.map { "\n" + section($0) }.joined()
    }

    /// appending is `text` with `records` added at the end, starting a new file with the header.
    static func appending(_ records: [Record], to text: String) -> String {
        let base = text.isEmpty ? header : text.hasSuffix("\n") ? text : text + "\n"
        return base + records.map { "\n" + section($0) }.joined()
    }

    private static func key(_ name: String) -> String {
        name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } ? name : string(name)
    }

    private static func list(_ words: [String]) -> String {
        "[" + words.map(string).joined(separator: ", ") + "]"
    }

    /// string is a TOML literal string, which keeps a Windows path's backslashes, unless the value holds a quote or a
    /// control character.
    static func string(_ value: String) -> String {
        if !value.contains("'"), !value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return "'\(value)'" }
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\t": escaped += "\\t"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7f { escaped += String(format: "\\u%04X", scalar.value) } else { escaped.unicodeScalars.append(scalar) }
            }
        }
        return "\"\(escaped)\""
    }
}

extension RemoteCommands {
    /// add appends `record` to the `remotes.conf` in `configDirectory`, creating it with its header; it refuses a name the
    /// file already defines or a record whose command cannot be built, and never rewrites what is there.
    public static func add(_ record: RemotesConf.Record, configDirectory: URL) throws {
        guard RemoteSession.isHost(record.name) else { throw AddRefusal("'\(record.name)' is not a usable remote name") }
        let url = configDirectory.appendingPathComponent("remotes.conf")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var conf = existing.isEmpty ? RemotesConf() : RemotesConf.parse(existing).conf
        if conf.record(named: record.name) != nil { throw AddRefusal("'\(record.name)' is already in remotes.conf") }
        conf.records.append(record)
        if case .failure(let refusal) = conf.argv(record) { throw AddRefusal("'\(record.name)' \(refusal)") }
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        try Data(RemotesConf.appending([record], to: existing).utf8).write(to: url, options: .atomic)
    }

    public struct AddRefusal: Error, CustomStringConvertible {
        public let description: String
        init(_ description: String) { self.description = description }
    }
}
