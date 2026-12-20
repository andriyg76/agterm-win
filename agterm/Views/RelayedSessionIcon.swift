import AppKit

/// RelayedSessionIcon is a relayed session's twin cloud (#763): `smoke`, filled when flagged, bold when split, and
/// slashed while offline. SF Symbols has no `smoke.slash`, so that one is `smoke` with a slash cut through it.
@MainActor
enum RelayedSessionIcon {
    private static var cache: [Int: NSImage] = [:]

    static func image(split: Bool, flagged: Bool, offline: Bool) -> NSImage? {
        let key = (split ? 1 : 0) | (flagged ? 2 : 0) | (offline ? 4 : 0)
        if let known = cache[key] { return known }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: split ? .bold : .regular)
        guard let base = NSImage(systemSymbolName: flagged ? "smoke.fill" : "smoke", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        let image = offline ? slashed(base, width: split ? 1.7 : 1.1) : base
        image.isTemplate = true
        cache[key] = image
        return image
    }

    // the slash is cleared from the symbol with a wider stroke first, so it reads apart from the clouds' edges
    private static func slashed(_ base: NSImage, width: CGFloat) -> NSImage {
        NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: rect.minX + rect.width * 0.14, y: rect.maxY - rect.height * 0.14))
            slash.line(to: NSPoint(x: rect.maxX - rect.width * 0.14, y: rect.minY + rect.height * 0.14))
            slash.lineCapStyle = .round
            NSGraphicsContext.current?.compositingOperation = .clear
            slash.lineWidth = width + 1.6
            slash.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setStroke()
            slash.lineWidth = width
            slash.stroke()
            return true
        }
    }
}
