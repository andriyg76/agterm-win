import Foundation
import TOMLDecoder

/// RemotesMigration moves agterm-win's remotes into the TOML `remotes.conf` once: a macOS-format `remotes.conf` becomes
/// `ssh` records (the original kept as `remotes.conf.mac`), then each `remote.properties` line becomes a `cmd` record
/// with its command as written, and the file is renamed `remote.properties.migrated`; last, `retireWindowsShells`. A step
/// that cannot write leaves its source untouched.
public enum RemotesMigration {
    /// run migrates what `configDirectory` holds and says what it did, one sentence per step; nothing when there was
    /// nothing to move.
    public static func run(configDirectory: URL) -> [String] {
        let conf = configDirectory.appendingPathComponent("remotes.conf")
        let manager = FileManager.default
        var notes: [String] = []
        var text = (try? String(contentsOf: conf, encoding: .utf8)) ?? ""

        if let converted = macFormat(text) {
            let kept = vacant(configDirectory.appendingPathComponent("remotes.conf.mac"))
            do {
                try manager.copyItem(at: conf, to: kept)
                try Data(converted.text.utf8).writeAtomically(to: conf)
                text = converted.text
                notes.append("remotes.conf was converted from the macOS format to TOML (\(converted.count) remote(s)); "
                             + "the original is \(kept.lastPathComponent)")
            } catch {
                return notes + ["remotes.conf is in the macOS format and could not be converted: \(error.localizedDescription)"]
            }
        }

        notes += moveProperties(configDirectory: configDirectory, text: &text)
        if let note = retireWindowsShells(conf: conf, text: text) { notes.append(note) }
        return notes
    }

    private static func moveProperties(configDirectory: URL, text: inout String) -> [String] {
        let conf = configDirectory.appendingPathComponent("remotes.conf")
        let properties = configDirectory.appendingPathComponent(RemoteCommands.propertiesFileName)
        let manager = FileManager.default
        guard manager.fileExists(atPath: properties.path) else { return [] }
        guard let source = try? String(contentsOf: properties, encoding: .utf8) else {
            return ["\(RemoteCommands.propertiesFileName) could not be read, so it was not moved into remotes.conf"]
        }
        guard text.isEmpty || (try? TOMLTable(source: text)) != nil else {
            return ["\(RemoteCommands.propertiesFileName) was not moved: remotes.conf is not valid TOML; fix it and restart"]
        }
        let parsed = RemoteCommands.parse(source)
        let defined = Set(RemotesConf.parse(text).conf.records.map(\.name))
        let moving = parsed.commands.entries.filter { !defined.contains($0.name) }
        let migrated = vacant(configDirectory.appendingPathComponent(RemoteCommands.propertiesFileName + ".migrated"))
        do {
            if !moving.isEmpty {
                let records = moving.map { RemotesConf.Record(name: $0.name, kind: .cmd, target: $0.value) }
                try manager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
                text = RemotesConf.appending(records, to: text)
                try Data(text.utf8).writeAtomically(to: conf)
            }
            try manager.moveItem(at: properties, to: migrated)
        } catch {
            return ["\(RemoteCommands.propertiesFileName) could not be moved into remotes.conf: \(error.localizedDescription)"]
        }
        let skipped = parsed.commands.entries.count - moving.count
        return ["\(moving.count) remote(s) moved from \(RemoteCommands.propertiesFileName) into remotes.conf"
                + (skipped > 0 ? ", \(skipped) already there" : "")
                + (parsed.diagnostics.isEmpty ? "" : ", \(parsed.diagnostics.count) unreadable line(s) left behind")
                + "; the old file is \(migrated.lastPathComponent)"]
    }

    /// retireWindowsShells rewrites the `cmd` records #630 retires, keeping the original beside the file: one running
    /// `agterm-ssh.exe` runs `agterm-sh.exe` from the same folder, and one running a Windows shell, which reached a
    /// Windows host through the cmd transport #608 removed, is commented out. It finds nothing to do once it has run.
    private static func retireWindowsShells(conf: URL, text: String) -> String? {
        guard let retired = retiringWindowsShells(text) else { return nil }
        let kept = vacant(conf.deletingLastPathComponent().appendingPathComponent("remotes.conf.before-agterm-sh"))
        do {
            try FileManager.default.copyItem(at: conf, to: kept)
            try Data(retired.text.utf8).writeAtomically(to: conf)
        } catch {
            return "remotes.conf names agterm-ssh.exe or a Windows shell and could not be updated: \(error.localizedDescription)"
        }
        return ([retired.renamed.isEmpty ? nil : "\(retired.renamed.joined(separator: ", ")) now run agterm-sh.exe",
                 retired.commented.isEmpty ? nil
                     : "\(retired.commented.joined(separator: ", ")) commented out: a Windows host is reached through its agterm-sh.exe"]
            .compactMap { $0 }.joined(separator: "; ")) + "; the original is \(kept.lastPathComponent)"
    }

    static let windowsShells: Set<String> = ["cmd", "powershell", "pwsh"]

    static func retiringWindowsShells(_ text: String) -> (text: String, renamed: [String], commented: [String])? {
        let conf = RemotesConf.parse(text).conf
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var renamed: [String] = [], commented: [String] = []
        // bottom up, so a record's inserted comment line moves no record still to come
        for record in conf.records.reversed() where record.kind == .cmd && record.line > 0 {
            guard case .success(let argv) = conf.argv(record), let program = argv.first else { continue }
            var base = program.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init)?.lowercased() ?? ""
            if base.hasSuffix(".exe") { base.removeLast(4) }
            let start = record.line - 1
            var end = start + 1
            while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("[") { end += 1 }
            if base == "agterm-ssh" {
                for index in start..<end {
                    lines[index] = lines[index].replacingOccurrences(of: "agterm-ssh.exe", with: "agterm-sh.exe", options: .caseInsensitive)
                }
                renamed.insert(record.name, at: 0)
            } else if windowsShells.contains(base) {
                for index in start..<end where !lines[index].trimmingCharacters(in: .whitespaces).isEmpty
                    && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                    lines[index] = "# " + lines[index]
                }
                lines.insert("# agterm-win no longer reaches a Windows host through cmd; run its agterm-sh.exe: cmd = '\"…\\agterm-sh.exe\" -c {cmd}'",
                             at: start)
                commented.insert(record.name, at: 0)
            }
        }
        return renamed.isEmpty && commented.isEmpty ? nil : (lines.joined(separator: "\n"), renamed, commented)
    }

    /// macFormat is `text` as `ssh` records when it is a macOS `remotes.conf`: not TOML, no `=` on any line, and at least
    /// one `destination [label]` entry. The label becomes the name when it is a usable one, else the destination does.
    static func macFormat(_ text: String) -> (text: String, count: Int)? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (try? TOMLTable(source: text)) == nil else { return nil }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !lines.contains(where: { !$0.hasPrefix("#") && $0.contains("=") }) else { return nil }
        let entries = parseRemotesConf(text).remotes.entries
        guard !entries.isEmpty else { return nil }
        let destinations = Set(entries.map(\.destination))
        var names: Set<String> = []
        let records = entries.map { entry -> RemotesConf.Record in
            let free = !names.contains(entry.label) && (entry.label == entry.destination || !destinations.contains(entry.label))
            let name = RemoteSession.isHost(entry.label) && free ? entry.label : entry.destination
            names.insert(name)
            return RemotesConf.Record(name: name, kind: .ssh, target: entry.destination)
        }
        return (RemotesConf.template(records), entries.count)
    }

    /// vacant is `url`, or the first `url.N` nothing occupies, so a kept original never overwrites an earlier one.
    private static func vacant(_ url: URL) -> URL {
        var candidate = url
        var index = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = URL(fileURLWithPath: url.path + ".\(index)")
            index += 1
        }
        return candidate
    }
}
