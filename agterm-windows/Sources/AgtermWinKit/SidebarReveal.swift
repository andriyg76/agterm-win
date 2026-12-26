import Foundation
import agtermCore

/// SidebarReveal keeps each store's `SidebarRevealState` beside it, since a window lists its local store and every
/// server's and the drawn sidebar reads them all.
@MainActor
public final class SidebarReveal {
    public var state = SidebarRevealState()

    private static var reveals: [ObjectIdentifier: (store: Weak, reveal: SidebarReveal)] = [:]

    private final class Weak {
        weak var store: AppStore?
        init(_ store: AppStore) { self.store = store }
    }

    /// of is `store`'s reveal, made on first use.
    public static func of(_ store: AppStore) -> SidebarReveal {
        reveals = reveals.filter { $0.value.store.store != nil }
        if let known = reveals[ObjectIdentifier(store)] { return known.reveal }
        let reveal = SidebarReveal()
        reveals[ObjectIdentifier(store)] = (Weak(store), reveal)
        return reveal
    }
}
