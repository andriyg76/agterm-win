import Foundation

/// RemoteCommands is agterm-win's remotes: each name is a remote reached by its own command in place of `ssh <host>`.
/// On Windows they live in the TOML `remotes.conf` (`RemotesConf`); elsewhere in `remote.properties`.
/// Every remote invocation runs that command followed by `/bin/sh -c SCRIPT` as three more arguments, so the command
/// must run its arguments as one program (`wsl.exe -d NAME -e`, `docker exec -i NAME`). A name the file does not
/// define is an ssh destination.
public struct RemoteCommands: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let name: String
        /// argv is the command split into words: whitespace separates them, and double or single quotes keep one.
        public let argv: [String]
        public let line: Int
        /// value is a `remote.properties` entry's command as written.
        public var value = ""
        /// record is the `remotes.conf` record the entry was built from.
        public var record: RemotesConf.Record?
        /// forwardArgv is the command that holds the record's `forward` tunnels, nil when it has none.
        public var forwardArgv: [String]?
    }

    #if os(Windows)
    public static let fileName = "remotes.conf"
    #else
    public static let fileName = "remote.properties"
    #endif
    public static let propertiesFileName = "remote.properties"
    public let entries: [Entry]
    /// conf is the `remotes.conf` the entries were built from, nil for the properties format and transient lines.
    public let conf: RemotesConf?

    public init(entries: [Entry] = [], conf: RemotesConf? = nil) {
        self.entries = entries
        self.conf = conf
    }

    /// ensureContainer makes `name`'s container run when its record has `create` (see `RemotesConf.ensureContainer`);
    /// nil for any other remote.
    public func ensureContainer(_ name: String, recreate: Bool = false, run: RemotesConf.Run) throws -> RemotesConf.ContainerOutcome? {
        guard let conf, let record = conf.record(named: name) else { return nil }
        return try conf.ensureContainer(record, recreate: recreate, run: run)
    }

    public func command(for name: String) -> [String]? {
        entries.first { $0.name == name }?.argv
    }

    /// invocation is `name`'s command running `words`. `{tty}` in the line becomes `-t` on an `interactive` call (a
    /// pane's attach) and is dropped on the others, which run on pipes. `{cmd}` takes `words` as one quoted word, for a
    /// client that hands its arguments to a login shell as one line: POSIX quotes, or a `cmd /d /c` line in double
    /// quotes, which cmd and PowerShell both read. A line without `{cmd}` gets `words` appended.
    public func invocation(for name: String, _ words: [String], interactive: Bool = false) -> [String]? {
        guard let line = command(for: name) else { return nil }
        let joined = words.count == 4 && words[0] == "cmd" ? "cmd /d /c \"\(words[3])\"" : CommandRestore.shellQuotedLine(words)
        var argv: [String] = []
        var carried = false
        for word in line {
            switch word {
            case "{tty}": if interactive { argv.append("-t") }
            case "{cmd}": argv.append(joined); carried = true
            default: argv.append(word)
            }
        }
        return carried ? argv : argv + words
    }

    public var names: [String] { entries.map(\.name) }

    /// outputText decodes what a remote's command printed: a Windows launcher's own messages (wsl.exe's) are UTF-16LE,
    /// the remote's output UTF-8.
    public static func outputText(_ data: Data) -> String {
        let bytes = [UInt8](data)
        guard bytes.count >= 2, bytes.count % 2 == 0, bytes[1] == 0 || bytes.starts(with: [0xFF, 0xFE]) else {
            return String(decoding: bytes, as: UTF8.self)
        }
        let units = stride(from: 0, to: bytes.count, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
        return String(decoding: units.first == 0xFEFF ? Array(units.dropFirst()) : units, as: UTF16.self)
    }

    /// path is the file in a resolved config directory, beside `keymap.conf`.
    public static func path(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent(fileName)
    }

    /// load parses the file at `url`. A missing file defines nothing; one that exists and cannot be read is a
    /// diagnostic, never read as empty without one.
    public static func load(at url: URL) -> (commands: RemoteCommands, diagnostics: [KeymapDiagnostic]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (RemoteCommands(), []) }
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            #if os(Windows)
            let (conf, diagnostics) = RemotesConf.parse(text)
            let built = conf.commands()
            return (built.commands, diagnostics + built.diagnostics)
            #else
            return parse(text)
            #endif
        } catch {
            return (RemoteCommands(), [KeymapDiagnostic(line: 0, message: "could not read \(fileName): \(error.localizedDescription)")])
        }
    }

    /// template is a new file: the format in a comment header, then one `name = command` line per entry.
    public static func template(_ entries: [(name: String, command: String)]) -> String {
        #if os(Windows)
        return RemotesConf.template(entries.map { RemotesConf.Record(name: $0.name, kind: .cmd, target: $0.command) })
        #else
        return propertiesTemplate(entries)
        #endif
    }

    static func propertiesTemplate(_ entries: [(name: String, command: String)]) -> String {
        let header = """
        # remote.properties: remotes agterm reaches by a command of their own instead of ssh.
        # One `name = command` per line; `#` and `!` start a comment line. A name used as a host
        # (window remote open NAME, session new --remote NAME, server install NAME) runs the command
        # followed by `/bin/sh -c SCRIPT`, so the command must run its arguments as a program.
        # Words split at whitespace; quote a word holding spaces. Write a backslash as \\\\.
        # Any other host is an ssh destination. agterm never rewrites this file.

        """
        return header + entries.map { "\($0.name) = \($0.command)\n" }.joined()
    }

    /// parse reads the properties format: logical lines joined at a trailing backslash, `#`/`!` comment lines, the
    /// key ending at the first unescaped `=`, `:` or whitespace, and `\t`, `\n`, `\r`, `\f`, `\uXXXX` and `\x` escapes.
    /// A bad line is diagnosed and skipped; the first definition of a name wins.
    public static func parse(_ text: String) -> (commands: RemoteCommands, diagnostics: [KeymapDiagnostic]) {
        var entries: [Entry] = []
        var diagnostics: [KeymapDiagnostic] = []
        for (number, line) in logicalLines(text) {
            let (rawKey, rawValue) = split(line)
            guard let key = unescape(rawKey), let value = unescape(rawValue) else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "malformed \\u escape; line skipped"))
                continue
            }
            guard !key.isEmpty else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "line has no name; skipped"))
                continue
            }
            guard RemoteSession.isHost(key) else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "'\(key)' is not a usable remote name; skipped"))
                continue
            }
            guard let argv = words(value) else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "command for '\(key)' has an unclosed quote; skipped"))
                continue
            }
            guard !argv.isEmpty else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "'\(key)' has no command; skipped"))
                continue
            }
            guard !entries.contains(where: { $0.name == key }) else {
                diagnostics.append(KeymapDiagnostic(line: number, message: "remote '\(key)' is already defined; line skipped"))
                continue
            }
            entries.append(Entry(name: key, argv: argv, line: number, value: value))
        }
        return (RemoteCommands(entries: entries), diagnostics)
    }

    /// logicalLines are the non-blank, non-comment lines, a continuation joined to its line with its leading
    /// whitespace dropped, each with the number of its first physical line.
    private static func logicalLines(_ text: String) -> [(Int, Substring)] {
        let physical = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        var lines: [(Int, Substring)] = []
        var index = 0
        while index < physical.count {
            let start = index
            var line = physical[index].drop { $0 == " " || $0 == "\t" || $0 == "\u{0C}" }
            index += 1
            if line.isEmpty || line.first == "#" || line.first == "!" { continue }
            var joined = ""
            while line.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1 {
                joined += line.dropLast()
                guard index < physical.count else { line = ""; break }
                line = physical[index].drop { $0 == " " || $0 == "\t" || $0 == "\u{0C}" }
                index += 1
            }
            lines.append((start + 1, Substring(joined + line)))
        }
        return lines
    }

    /// split ends the key at the first unescaped separator and skips whitespace and one `=` or `:` after it.
    private static func split(_ line: Substring) -> (Substring, Substring) {
        var escaped = false
        var end = line.endIndex
        for index in line.indices {
            let character = line[index]
            if escaped { escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "=" || character == ":" || character == " " || character == "\t" || character == "\u{0C}" {
                end = index
                break
            }
        }
        var rest = line[end...].drop { $0 == " " || $0 == "\t" || $0 == "\u{0C}" }
        if rest.first == "=" || rest.first == ":" { rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" || $0 == "\u{0C}" } }
        return (line[..<end], rest)
    }

    private static func unescape(_ text: Substring) -> String? {
        var result = ""
        var characters = text.makeIterator()
        while let character = characters.next() {
            guard character == "\\" else { result.append(character); continue }
            guard let escaped = characters.next() else { break }
            switch escaped {
            case "t": result.append("\t")
            case "n": result.append("\n")
            case "r": result.append("\r")
            case "f": result.append("\u{0C}")
            case "u":
                var hex = ""
                for _ in 0..<4 { if let digit = characters.next() { hex.append(digit) } }
                guard hex.count == 4, let value = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(value) else { return nil }
                result.unicodeScalars.append(scalar)
            default: result.append(escaped)
            }
        }
        return result
    }

    /// words splits a command at unquoted whitespace; nil for an unclosed quote.
    static func words(_ text: String) -> [String]? {
        var words: [String] = []
        var word: String?
        var quote: Character?
        for character in text {
            if let open = quote {
                if character == open { quote = nil } else { word?.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
                word = word ?? ""
            } else if character.isWhitespace {
                if let finished = word { words.append(finished) }
                word = nil
            } else {
                word = (word ?? "") + String(character)
            }
        }
        guard quote == nil else { return nil }
        if let word { words.append(word) }
        return words
    }
}

extension RemoteCommands {
    /// current is the file in the directory `use` named, read again whenever its modification date or size changes,
    /// so an edit applies to the next remote command without a reload. Empty until `use` is called.
    public static var current: RemoteCommands { registry.current() }

    /// use names the config directory `current` reads; `diagnostics` hears each read that found problems.
    public static func use(configDirectory: URL?, diagnostics: (@Sendable ([KeymapDiagnostic]) -> Void)? = nil) {
        registry.use(configDirectory.map(path(configDirectory:)), diagnostics: diagnostics)
    }

    /// useConfigured points `current` at the config directory a CLI shares with its app: Settings' choice, else
    /// `<AGTERM_STATE_DIR>/config`, else `~/.config/agterm`. agterm-win has no such setting and exports its state
    /// directory to its sessions, so only a non-default one isolates the config there.
    public static func useConfigured(environment: [String: String] = ProcessInfo.processInfo.environment) {
        let stateDir = environment["AGTERM_STATE_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if os(Windows)
        let isolated = ControlResolve.isCustomStateDirectory(environment: environment) ? stateDir : nil
        use(configDirectory: ConfigPaths.configDirectory(setting: nil, stateDir: isolated, home: home))
        #else
        let settings = SettingsStore(directory: stateDir.map { URL(fileURLWithPath: $0) } ?? PersistenceStore.defaultDirectory).load()
        use(configDirectory: ConfigPaths.configDirectory(setting: settings.configDirectory, stateDir: stateDir, home: home))
        #endif
    }

    /// defineTransient makes `name` a remote running `line` until the app exits, beside the file's entries and never
    /// written to it; it answers why it refuses. A name the file defines keeps the file's command, and redefining a
    /// transient name replaces its line.
    public static func defineTransient(name: String, line: String) -> String? {
        guard RemoteSession.isHost(name) else { return "'\(name)' is not a usable remote name" }
        guard let argv = words(line), !argv.isEmpty else { return "the line for '\(name)' is empty or has an unclosed quote" }
        return registry.defineTransient(Entry(name: name, argv: argv, line: 0))
    }

    private static let registry = Registry()

    private final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var url: URL?
        private var stamp: [FileAttributeKey: AnyHashable]?
        private var commands = RemoteCommands()
        private var diagnostics: (@Sendable ([KeymapDiagnostic]) -> Void)?
        private var transient: [Entry] = []

        func defineTransient(_ entry: Entry) -> String? {
            let file = current()
            lock.lock()
            defer { lock.unlock() }
            if let defined = file.entries.first(where: { $0.name == entry.name && $0.line > 0 }) {
                return defined.argv == entry.argv ? nil : "'\(entry.name)' is defined in \(RemoteCommands.fileName) with another command"
            }
            transient.removeAll { $0.name == entry.name }
            transient.append(entry)
            return nil
        }

        func use(_ url: URL?, diagnostics: (@Sendable ([KeymapDiagnostic]) -> Void)?) {
            lock.lock()
            defer { lock.unlock() }
            self.url = url
            self.diagnostics = diagnostics
            stamp = nil
            commands = RemoteCommands()
        }

        func current() -> RemoteCommands {
            lock.lock()
            guard let url else { let extra = transient; lock.unlock(); return RemoteCommands(entries: extra) }
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let now: [FileAttributeKey: AnyHashable] = [.modificationDate: attributes?[.modificationDate] as? Date ?? .distantPast,
                                                        .size: attributes?[.size] as? Int ?? -1]
            guard now != stamp else { let merged = merging(commands); lock.unlock(); return merged }
            let loaded = RemoteCommands.load(at: url)
            stamp = now
            commands = loaded.commands
            let merged = merging(loaded.commands)
            let report = diagnostics
            lock.unlock()
            if !loaded.diagnostics.isEmpty { report?(loaded.diagnostics) }
            return merged
        }

        /// merging puts the transient remotes after the file's, a name the file defines keeping the file's command.
        private func merging(_ file: RemoteCommands) -> RemoteCommands {
            RemoteCommands(entries: file.entries + transient.filter { entry in !file.entries.contains { $0.name == entry.name } }, conf: file.conf)
        }
    }
}
