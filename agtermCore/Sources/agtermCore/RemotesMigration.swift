import Foundation
import TOMLDecoder

/// RemotesMigration moves agterm-win's remotes into the TOML `remotes.conf` once: a macOS-format `remotes.conf` becomes
/// `ssh` records (the original kept as `remotes.conf.mac`), then each `remote.properties` line becomes a `cmd` record
/// with its command as written, and the file is renamed `remote.properties.migrated`. A step that cannot write leaves
/// its source untouched.
public enum RemotesMigration {
    /// run migrates what `configDirectory` holds and says what it did, one sentence per step; nothing when there was
    /// nothing to move.
    public static func run(configDirectory: URL) -> [String] {
        let conf = configDirectory.appendingPathComponent("remotes.conf")
        let properties = configDirectory.appendingPathComponent(RemoteCommands.propertiesFileName)
        let manager = FileManager.default
        var notes: [String] = []
        var text = (try? String(contentsOf: conf, encoding: .utf8)) ?? ""

        if let converted = macFormat(text) {
            let kept = vacant(configDirectory.appendingPathComponent("remotes.conf.mac"))
            do {
                try manager.copyItem(at: conf, to: kept)
                try Data(converted.text.utf8).write(to: conf, options: .atomic)
                text = converted.text
                notes.append("remotes.conf was converted from the macOS format to TOML (\(converted.count) remote(s)); "
                             + "the original is \(kept.lastPathComponent)")
            } catch {
                return notes + ["remotes.conf is in the macOS format and could not be converted: \(error.localizedDescription)"]
            }
        }

        guard manager.fileExists(atPath: properties.path) else { return notes }
        guard let source = try? String(contentsOf: properties, encoding: .utf8) else {
            return notes + ["\(RemoteCommands.propertiesFileName) could not be read, so it was not moved into remotes.conf"]
        }
        guard text.isEmpty || (try? TOMLTable(source: text)) != nil else {
            return notes + ["\(RemoteCommands.propertiesFileName) was not moved: remotes.conf is not valid TOML; fix it and restart"]
        }
        let parsed = RemoteCommands.parse(source)
        let defined = Set(RemotesConf.parse(text).conf.records.map(\.name))
        let moving = parsed.commands.entries.filter { !defined.contains($0.name) }
        let migrated = vacant(configDirectory.appendingPathComponent(RemoteCommands.propertiesFileName + ".migrated"))
        do {
            if !moving.isEmpty {
                let records = moving.map { RemotesConf.Record(name: $0.name, kind: .cmd, target: $0.value) }
                try manager.createDirectory(at: configDirectory, withIntermediateDirectories: true)
                try Data(RemotesConf.appending(records, to: text).utf8).write(to: conf, options: .atomic)
            }
            try manager.moveItem(at: properties, to: migrated)
        } catch {
            return notes + ["\(RemoteCommands.propertiesFileName) could not be moved into remotes.conf: \(error.localizedDescription)"]
        }
        let skipped = parsed.commands.entries.count - moving.count
        notes.append("\(moving.count) remote(s) moved from \(RemoteCommands.propertiesFileName) into remotes.conf"
                     + (skipped > 0 ? ", \(skipped) already there" : "")
                     + (parsed.diagnostics.isEmpty ? "" : ", \(parsed.diagnostics.count) unreadable line(s) left behind")
                     + "; the old file is \(migrated.lastPathComponent)")
        return notes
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
