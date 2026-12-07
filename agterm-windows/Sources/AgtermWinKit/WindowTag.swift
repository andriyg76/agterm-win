import agtermCore

/// WindowTag is an optional per-window marker in the title bar (fork-only): a tint swatch beside the app icon and an
/// optional short label. Absent when `color` is nil.
public struct WindowTag: Equatable, Sendable {
    public var color: TintValue
    public var label: String?

    public init(color: TintValue, label: String? = nil) {
        self.color = color
        self.label = label?.isEmpty == true ? nil : label
    }

    public init?(color: TintValue?, label: String?) {
        guard let color else { return nil }
        self.init(color: color, label: label)
    }

}

extension TitleBar {
    /// tagSpan is the client strip for the window tag; empty when there is no tag.
    public func tagSpan(tag: WindowTag?) -> Span {
        guard let tag else { return Span(left: appIcon.right, right: appIcon.right) }
        return Span(left: appIcon.right, right: appIcon.right + tagWidth(tag))
    }

    /// chromeAnchor is where the sidebar toggle and following chrome begin: after the app icon and optional tag.
    public func chromeAnchor(tag: WindowTag?) -> Int32 {
        tagSpan(tag: tag).right
    }

    private func tagWidth(_ tag: WindowTag) -> Int32 {
        let gap = actionWidth / 4
        let dot = actionWidth * 14 / 40
        guard let label = tag.label else { return dot + gap }
        let chars = min(label.count, 20)
        let scaled = { (value: Int32) in Int32((Int64(value) * Int64(dpi) + 48) / 96) }
        return dot + gap + scaled(Int32(8 * chars + 10))
    }
}