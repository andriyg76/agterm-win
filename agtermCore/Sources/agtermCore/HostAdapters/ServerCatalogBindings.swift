import Foundation

/// ServerCatalogBindings is which open server window shows which agterm-server catalog, for a host that keys its server
/// windows by remote; a Mac keeps the same rule in `WindowLibrary.bindCatalog`, keyed by window (a fork delta). Two
/// remotes can be two names for one server (an ssh alias and a docker record, say), and a second window bound to the
/// same catalog would take the first one's subscription over without a word. The second is refused instead: its window
/// closes, the first comes forward, and `window remote open` answers with the first one's id.
@MainActor
public final class ServerCatalogBindings {
    public enum Binding: Equatable, Sendable {
        case bound
        /// duplicate names the open window that already shows this catalog.
        case duplicate(String)
    }

    private var keys: [UUID: String] = [:]
    /// duplicates are windows refused this run, by key, with the window they turned out to be, for `settled`.
    private var duplicates: [String: String] = [:]

    public init() {}

    /// bind records that window `key` reported catalog `catalogID`, refusing it when another window already shows it.
    public func bind(_ catalogID: UUID, key: String) -> Binding {
        if let other = keys[catalogID], other != key {
            duplicates[key] = other
            return .duplicate(other)
        }
        // a window whose server changed its catalog (a reinstall) shows only the new one
        for (catalog, bound) in keys where bound == key && catalog != catalogID { keys[catalog] = nil }
        keys[catalogID] = key
        duplicates[key] = nil
        return .bound
    }

    /// release forgets what window `key` showed: it closed or stopped, so another window may show that catalog now.
    public func release(_ key: String) {
        for (catalog, bound) in keys where bound == key { keys[catalog] = nil }
    }

    /// opening starts window `key` afresh: a refusal of an earlier open no longer answers for it.
    public func opening(_ key: String) { duplicates[key] = nil }

    /// settled is the window that shows `key`'s server once that is known: another window's key for a duplicate, `key`
    /// itself once it no longer connects, nil while it does.
    public func settled(_ key: String, connecting: Bool) -> String? {
        if let other = duplicates[key] { return other }
        return connecting ? nil : key
    }
}
