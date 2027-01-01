import Foundation

/// Localizer answers a key in one locale: from its own catalog, then each parent's, then the base's, then the key
/// itself, so a missing string never blanks the interface.
public struct Localizer: Sendable {
    public let tag: String
    private let layers: [LocaleCatalog]

    public init(tag: String, layers: [LocaleCatalog]) {
        self.tag = tag
        self.layers = layers
    }

    /// load builds `tag`'s chain from `manifest`, reading each catalog from `directory`; an unreadable one is skipped.
    public static func load(tag: String, manifest: LocaleManifest, directory: URL) -> Localizer {
        let chain = manifest.chain(tag)
        let layers = chain.compactMap { try? LocaleCatalog.load(directory.appendingPathComponent($0.file)) }
        return Localizer(tag: chain.first?.tag ?? LocaleManifest.base, layers: layers)
    }

    public static let empty = Localizer(tag: LocaleManifest.base, layers: [])

    /// sourceBase is the checkout's `en.json`, so tests and tools read English rather than keys; a shipped app has no
    /// checkout and sets `L10n.current` from its bundled catalogs at launch.
    static let sourceBase: Localizer = {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/locales/en.json")
        return Localizer(tag: LocaleManifest.base, layers: [(try? LocaleCatalog.load(file))].compactMap { $0 })
    }()

    public func string(_ key: String, _ arguments: [String: String] = [:]) -> String {
        interpolate(lookup(key) ?? key, arguments)
    }

    /// plural picks `key`'s form for `count` by the locale's CLDR rules, falling back to `key_other`, then `key`;
    /// `{{count}}` is filled with it.
    public func plural(_ key: String, count: Int, _ arguments: [String: String] = [:]) -> String {
        let category = PluralRules.category(count, language: tag)
        let text = lookup("\(key)_\(category.rawValue)") ?? lookup("\(key)_other") ?? lookup(key) ?? key
        return interpolate(text, arguments.merging(["count": String(count)]) { given, _ in given })
    }

    /// strings is every key under `prefix` with the text this locale shows for it, for the C++ shim's table.
    public func strings(prefix: String) -> [String: String] {
        var found: [String: String] = [:]
        for layer in layers.reversed() { for (key, text) in layer.strings where key.hasPrefix(prefix) { found[key] = text } }
        return found
    }

    /// english is `key` in the base catalog, the last layer of every chain, for text that leaves the interface.
    public func english(_ key: String, _ arguments: [String: String] = [:]) -> String {
        interpolate(layers.last?.strings[key] ?? key, arguments)
    }

    /// marked is this locale with every text in ⟦ ⟧, so a screenshot shows which words do not come from the catalog.
    public func marked() -> Localizer {
        Localizer(tag: tag, layers: layers.map { LocaleCatalog(strings: $0.strings.mapValues { "⟦\($0)⟧" }) })
    }

    func lookup(_ key: String) -> String? {
        for layer in layers { if let text = layer.strings[key] { return text } }
        return nil
    }

    func interpolate(_ text: String, _ arguments: [String: String]) -> String {
        guard !arguments.isEmpty, text.contains("{{") else { return text }
        var result = text
        for (name, value) in arguments { result = result.replacingOccurrences(of: "{{\(name)}}", with: value) }
        return result
    }
}

/// L10n is the interface's locale, set at launch, before the first window.
public enum L10n {
    // set on the main thread while install and probe threads may read it
    private static let lock = NSLock()
    nonisolated(unsafe) private static var shared = Localizer.sourceBase
    nonisolated(unsafe) private static var sharedManifest = LocaleManifest(locales: [])

    public static var current: Localizer {
        get { lock.withLock { shared } }
        set { lock.withLock { shared = newValue } }
    }

    /// manifest is the bundled languages, which Settings ▸ Language and `locale.list` offer; empty in host-free tests.
    public static var manifest: LocaleManifest {
        get { lock.withLock { sharedManifest } }
        set { lock.withLock { sharedManifest = newValue } }
    }

    public static func t(_ key: String, _ arguments: [String: String] = [:]) -> String { current.string(key, arguments) }

    public static func english(_ key: String, _ arguments: [String: String] = [:]) -> String { current.english(key, arguments) }

    public static func plural(_ key: String, count: Int, _ arguments: [String: String] = [:]) -> String {
        current.plural(key, count: count, arguments)
    }
}
