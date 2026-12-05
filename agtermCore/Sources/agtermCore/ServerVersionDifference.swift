import Foundation

/// ServerUpdatePolicy is what agterm-win does when a remote's agterm-server differs from the release it ships (#333).
public enum ServerUpdatePolicy: String, Codable, CaseIterable, Equatable, Sendable {
    /// ask asks, its default answer per `ServerVersionDifference`
    case ask
    /// replace installs the shipped server whenever the versions differ
    case replace
    /// older replaces only a server with the same suffix and a lower `x.y.z`, and keeps any other
    case older
}

/// ServerVersionDifference compares an installed agterm-server's version with the one a build ships. A version's suffix is
/// everything after its first `-`: `0.45.5-agw` has `agw`, and `0.45.6-agw.1`, `0.45.6-agw.2` and `0.45.6-agw.pre1` each
/// have their own.
public enum ServerVersionDifference: Equatable, Sendable {
    case same
    /// ask has `defaultUpdate` true where updating is the default answer, nil where the user picks with no default
    case ask(defaultUpdate: Bool?)
    case replace
    case keep

    public static func compare(installed: String, shipped: String) -> ServerVersionDifference {
        guard installed != shipped else { return .same }
        let have = parts(installed), want = parts(shipped)
        guard have.suffix == want.suffix, let old = numbers(have.release), let new = numbers(want.release) else {
            return .ask(defaultUpdate: nil)
        }
        return .ask(defaultUpdate: old.lexicographicallyPrecedes(new) ? true : nil)
    }

    /// resolve applies `policy` to the comparison: `ask` keeps it, the others answer it.
    public static func resolve(installed: String, shipped: String, policy: ServerUpdatePolicy) -> ServerVersionDifference {
        let difference = compare(installed: installed, shipped: shipped)
        guard case .ask(let defaultUpdate) = difference else { return difference }
        switch policy {
        case .ask: return difference
        case .replace: return .replace
        case .older: return defaultUpdate == true ? .replace : .keep
        }
    }

    /// suffix is what follows the version's first `-`, nil without one.
    public static func suffix(_ version: String) -> String? { parts(version).suffix.map(String.init) }

    static func parts(_ version: String) -> (release: Substring, suffix: Substring?) {
        guard let dash = version.firstIndex(of: "-") else { return (version[...], nil) }
        return (version[..<dash], version[version.index(after: dash)...])
    }

    private static func numbers(_ release: Substring) -> [Int]? {
        let fields = release.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard fields.count == 3, !fields.contains(nil) else { return nil }
        return fields.compactMap { $0 }
    }
}
