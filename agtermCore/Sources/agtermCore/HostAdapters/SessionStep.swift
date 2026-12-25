import Foundation

/// SessionStep is the scan behind Previous/Next Attention Session and Previous/Next Visible Session: from the current
/// session through the sidebar order to the next one a rule accepts, wrapping once and never landing on the current one.
/// `AppStore.navigateSession` steps its own sessions with it; a host whose sidebar holds rows the store does not (such
/// as agterm-win's server sessions) passes its own order and rule. Fork delta: upstream keeps the scan private in
/// `AppStore`.
public enum SessionStep {
    /// neighbor is the next id in `order` after `current` that `accepts` takes, in either direction, wrapping, scanning
    /// from `current`'s place even when `accepts` rejects it; nil when no other id is accepted. With `current` nil or not
    /// in `order`, the scan starts at the edge it moves away from, or, with `startAtFirst`, it is the first accepted id.
    public static func neighbor(of current: UUID?, in order: [UUID], forward: Bool, startAtFirst: Bool = false,
                                accepts: (UUID) -> Bool) -> UUID? {
        guard !order.isEmpty else { return nil }
        let index = current.flatMap { order.firstIndex(of: $0) }
        if startAtFirst, index == nil { return order.first(where: accepts) }
        let start = index ?? (forward ? -1 : order.count)
        for step in 1...order.count {
            let candidate = ((start + (forward ? step : -step)) % order.count + order.count) % order.count
            if candidate == index { break } // wrapped back to the current one, none other
            if accepts(order[candidate]) { return order[candidate] }
        }
        return nil
    }
}
