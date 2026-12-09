import Foundation

/// LocaleCatalog is one locale's strings, read from i18next v4 JSON: nested objects joined into dotted keys,
/// `{{name}}` placeholders, plural forms as `key_one`, `key_few`, … `key_other`.
public struct LocaleCatalog: Equatable, Sendable {
    public var strings: [String: String]

    public init(strings: [String: String] = [:]) { self.strings = strings }

    public init(json data: Data) throws {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        var strings: [String: String] = [:]
        func walk(_ object: [String: Any], prefix: String) {
            for (key, value) in object {
                let path = prefix.isEmpty ? key : prefix + "." + key
                if let text = value as? String {
                    strings[path] = text
                } else if let nested = value as? [String: Any] {
                    walk(nested, prefix: path)
                }
            }
        }
        walk(root, prefix: "")
        self.strings = strings
    }

    public static func load(_ url: URL) throws -> LocaleCatalog { try LocaleCatalog(json: Data(contentsOf: url)) }

    /// pluralBase is `key` without a plural suffix, nil for a key that has none.
    static func pluralBase(_ key: String) -> (base: String, category: PluralCategory)? {
        guard let underscore = key.lastIndex(of: "_"),
              let category = PluralCategory(rawValue: String(key[key.index(after: underscore)...])) else { return nil }
        return (String(key[..<underscore]), category)
    }

    /// placeholders are the `{{name}}` names in `text`.
    static func placeholders(_ text: String) -> Set<String> {
        var names: Set<String> = []
        var rest = text[...]
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            names.insert(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces))
            rest = rest[close.upperBound...]
        }
        return names
    }
}
