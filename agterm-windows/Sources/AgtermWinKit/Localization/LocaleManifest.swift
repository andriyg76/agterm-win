import Foundation

/// LocaleManifest is `Resources/locales/manifest.json`: every locale agterm-win knows, the bundled ones and those a
/// user adds, with the parent each falls back to (docs/plans/2026-12-09-localization.md).
public struct LocaleManifest: Codable, Equatable, Sendable {
    /// Tier says how a locale is chosen: base, core and regional ones follow the Windows language; dialect, community
    /// and fun ones only the user's own choice.
    public enum Tier: String, Codable, Sendable {
        case base, core, regional, dialect, community, fun

        public var followsSystem: Bool { self == .base || self == .core || self == .regional }

        /// isDialect is Settings ▸ Language's second list: a dialect or fun locale rides on a language, never replaces it.
        public var isDialect: Bool { self == .dialect || self == .fun }
    }

    public struct Entry: Codable, Equatable, Sendable {
        /// tag is the BCP 47 tag, the name `language` settings and `app.language` use.
        public var tag: String
        /// parent is the locale a missing key comes from, nil for the base; every chain ends in `LocaleManifest.base`.
        public var parent: String?
        /// endonym is the locale's own name for itself, what the picker shows.
        public var endonym: String
        public var tier: Tier
        /// file is the catalog's name beside the manifest; Weblate's BCP style, which is not always the tag.
        public var file: String
        /// overlay holds only the keys it changes, so its coverage is never a defect.
        public var overlay: Bool?

        public init(tag: String, parent: String?, endonym: String, tier: Tier, file: String, overlay: Bool? = nil) {
            self.tag = tag
            self.parent = parent
            self.endonym = endonym
            self.tier = tier
            self.file = file
            self.overlay = overlay
        }

        public var isOverlay: Bool { overlay ?? false }
    }

    public static let base = "en"

    public var locales: [Entry]

    public init(locales: [Entry]) { self.locales = locales }

    public func entry(_ tag: String) -> Entry? {
        locales.first { $0.tag.caseInsensitiveCompare(tag) == .orderedSame }
    }

    /// chain is `tag` and the parents it falls back to, ending in the base; a cycle or an unknown parent stops it there.
    public func chain(_ tag: String) -> [Entry] {
        var chain: [Entry] = []
        var next: String? = tag
        while let current = next, let entry = entry(current), !chain.contains(where: { $0.tag == entry.tag }) {
            chain.append(entry)
            next = entry.parent
        }
        if chain.last?.tag != Self.base, let base = entry(Self.base) { chain.append(base) }
        return chain
    }

    /// languages are Settings ▸ Language's first list: every locale but a dialect.
    public var languages: [Entry] { locales.filter { !$0.tier.isDialect } }

    /// language is the locale `tag` is a dialect of: the first of its chain that is not a dialect itself.
    public func language(of tag: String) -> Entry? { chain(tag).first { !$0.tier.isDialect } }

    /// dialects are those of `language`'s own language, matched by primary subtag, so `es-MX` lists the ones of `es`.
    public func dialects(of language: String) -> [Entry] {
        let primary = PluralRules.primary(language)
        return locales.filter { $0.tier.isDialect && self.language(of: $0.tag).map { PluralRules.primary($0.tag) } == primary }
    }

    public static func load(_ url: URL) throws -> LocaleManifest {
        try JSONDecoder().decode(LocaleManifest.self, from: Data(contentsOf: url))
    }
}
