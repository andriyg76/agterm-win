/// PluralCategory is a CLDR cardinal category, the suffix an i18next plural key carries (`files_one`).
public enum PluralCategory: String, CaseIterable, Sendable {
    case zero, one, two, few, many, other
}

/// PluralRules picks a whole number's CLDR cardinal category per language. It covers the languages the localization
/// plan names; any other language gets English's one/other.
public enum PluralRules {
    public static func category(_ count: Int, language: String) -> PluralCategory {
        let n = abs(count)
        let millions = n != 0 && n % 1_000_000 == 0
        switch primary(language) {
        case "uk", "be":
            if n % 10 == 1 && n % 100 != 11 { return .one }
            if (2...4).contains(n % 10) && !(12...14).contains(n % 100) { return .few }
            return .many
        case "fr", "pcm":
            if n == 0 || n == 1 { return .one }
            return millions && primary(language) == "fr" ? .many : .other
        case "es", "ca", "it", "pt":
            if n == 1 { return .one }
            return millions ? .many : .other
        case "he":
            if n == 1 { return .one }
            return n == 2 ? .two : .other
        case "tpi", "bi", "pis":
            return .other
        default:
            return n == 1 ? .one : .other
        }
    }

    /// categories are those `language` uses for whole numbers, what a catalog's plural key must provide.
    public static func categories(language: String) -> Set<PluralCategory> {
        Set([0, 1, 2, 3, 5, 11, 21, 1_000_000].map { category($0, language: language) })
    }

    static func primary(_ tag: String) -> String {
        String(tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "").lowercased()
    }
}
