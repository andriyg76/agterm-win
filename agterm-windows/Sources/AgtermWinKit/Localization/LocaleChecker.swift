/// LocaleChecker compares a catalog with the base's: the gate CI runs on every bundled catalog and `locale check` runs
/// on a user's.
public enum LocaleChecker {
    public enum Issue: Equatable, Sendable, CustomStringConvertible {
        /// missing is a base key a full catalog does not have; an overlay may leave any out.
        case missing(String)
        /// unknown is a key the base does not have, often one renamed since.
        case unknown(String)
        /// placeholders is a string whose `{{names}}` differ from the base's.
        case placeholders(key: String, expected: Set<String>, found: Set<String>)
        /// pluralForm is a plural form the locale's language needs and the catalog lacks.
        case pluralForm(key: String, category: PluralCategory)
        /// undescribed is a base key `en.meta.json` gives translators no description for.
        case undescribed(String)
        /// staleDescription is a description for a key the base no longer has.
        case staleDescription(String)

        public var description: String {
            switch self {
            case .missing(let key): "missing key \(key)"
            case .unknown(let key): "key \(key) is not in the base catalog"
            case .placeholders(let key, let expected, let found):
                "\(key): placeholders \(found.sorted()) differ from the base's \(expected.sorted())"
            case .pluralForm(let key, let category): "\(key): no \(category.rawValue) form"
            case .undescribed(let key): "\(key) has no description in en.meta.json"
            case .staleDescription(let key): "en.meta.json describes \(key), which en.json does not have"
            }
        }
    }

    public static func check(_ catalog: LocaleCatalog, language: String, overlay: Bool, base: LocaleCatalog) -> [Issue] {
        var issues: [Issue] = []
        let baseKeys = Set(base.strings.keys)
        let pluralBases = Set(baseKeys.compactMap { LocaleCatalog.pluralBase($0)?.base })
        func inBase(_ key: String) -> Bool {
            baseKeys.contains(key) || LocaleCatalog.pluralBase(key).map { pluralBases.contains($0.base) } == true
        }
        func basePlaceholders(_ key: String) -> Set<String>? {
            if let text = base.strings[key] { return LocaleCatalog.placeholders(text) }
            guard let plural = LocaleCatalog.pluralBase(key) else { return nil }
            return base.strings["\(plural.base)_other"].map(LocaleCatalog.placeholders)
        }
        for key in catalog.strings.keys.sorted() {
            guard inBase(key) else {
                issues.append(.unknown(key))
                continue
            }
            if let expected = basePlaceholders(key) {
                // a singular form may spell the number out instead of using {{count}}
                let found = LocaleCatalog.placeholders(catalog.strings[key] ?? "")
                let tolerated = LocaleCatalog.pluralBase(key) != nil ? found.union(["count"]) : found
                if tolerated != expected.union(LocaleCatalog.pluralBase(key) != nil ? ["count"] : []) {
                    issues.append(.placeholders(key: key, expected: expected, found: found))
                }
            }
        }
        let needed = PluralRules.categories(language: language)
        for pluralKey in pluralBases.sorted() {
            let present = Set(PluralCategory.allCases.filter { catalog.strings["\(pluralKey)_\($0.rawValue)"] != nil })
            guard !present.isEmpty || !overlay else { continue }
            for category in PluralCategory.allCases where needed.contains(category) && !present.contains(category) {
                issues.append(.pluralForm(key: pluralKey, category: category))
            }
        }
        if !overlay {
            for key in baseKeys.sorted() where LocaleCatalog.pluralBase(key) == nil && catalog.strings[key] == nil {
                issues.append(.missing(key))
            }
        }
        return issues
    }

    /// checkMeta pairs the base with its translator descriptions; a plural describes its key without the form suffix.
    public static func checkMeta(base: LocaleCatalog, meta: LocaleCatalog) -> [Issue] {
        let described = Set(base.strings.keys.map { LocaleCatalog.pluralBase($0)?.base ?? $0 })
        let missing = described.subtracting(meta.strings.keys).sorted().map(Issue.undescribed)
        let stale = Set(meta.strings.keys).subtracting(described).sorted().map(Issue.staleDescription)
        return missing + stale
    }
}
