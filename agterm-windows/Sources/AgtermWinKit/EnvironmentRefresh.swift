import Foundation

/// EnvironmentRefresh brings a running agterm up to the user's and the machine's environment variables, so a new session
/// finds a program installed since agterm started (#885). It carries over only what changed there: a variable agterm was
/// started with, or changed itself, stays.
public enum EnvironmentRefresh {
    /// changes is what to set, or to remove (nil), in `process` now that the saved environment went from `before` to `now`.
    /// Names compare without case, as Windows reads them.
    public static func changes(process: [String: String], before: [String: String], now: [String: String]) -> [String: String?] {
        let process = folded(process), before = folded(before), now = folded(now)
        var changes: [String: String?] = [:]
        for key in Set(before.keys).union(now.keys) {
            let old = before[key]?.value, new = now[key]?.value, own = process[key]?.value
            guard old != new else { continue }
            let name = process[key]?.name ?? now[key]?.name ?? key
            if key == "PATH" {
                let path = merged(own ?? "", before: old ?? "", now: new ?? "")
                if path != own { changes[name] = .some(path) }
            } else if own == old, own != new {
                changes[name] = .some(new)
            }
        }
        return changes
    }

    /// merged is `path` with the folders that left the saved PATH taken out and those new to it added: the saved one itself
    /// when that is what agterm was started with, else at the end.
    static func merged(_ path: String, before: String, now: String) -> String {
        if path == before { return now }
        let old = folders(before), new = folders(now), own = folders(path)
        let oldKeys = Set(old.map(key)), newKeys = Set(new.map(key)), ownKeys = Set(own.map(key))
        let kept = own.filter { newKeys.contains(key($0)) || !oldKeys.contains(key($0)) }
        return (kept + new.filter { !oldKeys.contains(key($0)) && !ownKeys.contains(key($0)) }).joined(separator: ";")
    }

    private static func folders(_ path: String) -> [String] { path.split(separator: ";").map(String.init) }

    private static func key(_ folder: String) -> String {
        let folder = folder.uppercased()
        return folder.hasSuffix("\\") ? String(folder.dropLast()) : folder
    }

    private static func folded(_ variables: [String: String]) -> [String: (name: String, value: String)] {
        Dictionary(variables.map { ($0.key.uppercased(), (name: $0.key, value: $0.value)) }) { first, _ in first }
    }
}
