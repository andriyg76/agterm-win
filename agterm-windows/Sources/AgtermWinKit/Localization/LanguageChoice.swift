/// LanguageChoice settles the interface's locale: the user's choice when the manifest has it, else the first Windows
/// display language a system-following locale matches, refined by the home region; else the base. No network.
public enum LanguageChoice {
    /// resolve picks from `manifest`. `chosen` is Settings ▸ Language (nil follows Windows), `preferred` the user's
    /// display languages in order (`GetUserPreferredUILanguages`), `homeRegion` their Windows region (`GetUserDefaultGeoName`).
    public static func resolve(chosen: String?, preferred: [String], homeRegion: String?, manifest: LocaleManifest) -> String {
        if let chosen, let entry = manifest.entry(chosen) { return entry.tag }
        let automatic = manifest.locales.filter(\.tier.followsSystem)
        func match(_ tag: String) -> String? {
            automatic.first { $0.tag.caseInsensitiveCompare(tag) == .orderedSame }?.tag
        }
        for language in preferred {
            let parts = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            guard let primary = parts.first?.lowercased() else { continue }
            let region = parts.dropFirst().first { $0.count == 2 || $0.count == 3 && $0.allSatisfy(\.isNumber) }
            let candidates = [region.map { "\(primary)-\($0)" }, homeRegion.map { "\(primary)-\($0)" }, primary].compactMap { $0 }
            if let found = candidates.lazy.compactMap(match).first { return found }
        }
        return LocaleManifest.base
    }
}
