import Foundation
import agtermCore

/// AgentStatusSettings are Settings ▸ Agent Status beside the blocked sound: each state's glyph color and shape, which
/// keystroke resets a glyph, attention navigation and auto-follow, stored and resolved as macOS's `AppSettings` fields of
/// the same names.
public struct AgentStatusSettings: Codable, Equatable, Sendable {
    public var activeStatusColorHex: String?
    public var blockedStatusColorHex: String?
    public var completedStatusColorHex: String?
    public var activeStatusShape: String?
    public var blockedStatusShape: String?
    public var completedStatusShape: String?
    public var statusReset: String?
    public var attentionIncludesActive: Bool?
    public var attentionNavigationAcrossWindows: Bool?
    public var autoFollowAttention: String?
    public var autoFollowStayOnActive: Bool?

    public init() {}

    /// states are the glyph states the tab lists, in macOS's order.
    public static let states: [AgentStatus] = [.active, .blocked, .completed]

    private var resolved: AppSettings {
        AppSettings(activeStatusColorHex: activeStatusColorHex, blockedStatusColorHex: blockedStatusColorHex,
                    completedStatusColorHex: completedStatusColorHex, activeStatusShape: activeStatusShape,
                    blockedStatusShape: blockedStatusShape, completedStatusShape: completedStatusShape, statusReset: statusReset,
                    attentionIncludesActive: attentionIncludesActive)
    }

    public var reset: StatusReset { resolved.effectiveStatusReset }
    public var includesActive: Bool { attentionIncludesActive ?? false }
    public var acrossWindows: Bool { attentionNavigationAcrossWindows ?? false }
    public var autoFollow: AppSettings.AutoFollowAttention { AppSettings.AutoFollowAttention(tolerant: autoFollowAttention) }

    /// shape is `status`'s chosen silhouette, the plain circle by default.
    public func shape(_ status: AgentStatus) -> StatusShape { resolved.effectiveStatusShape(for: status) ?? .circle }

    /// catalogStatus is `status`'s Settings shape and `#rrggbb` color as a viewer's catalog carries them, nil for the
    /// built-in default, so an iPhone draws the glyph this PC's sidebar draws (umputun/agterm#1226).
    public func catalogStatus(_ status: AgentStatus) -> (shape: StatusShape?, color: String?) {
        (resolved.effectiveStatusShape(for: status), resolved.statusColorHex(for: status))
    }

    /// rgb is `status`'s chosen color as 0xRRGGBB, the Mac app's default when none or an unreadable one is stored; nil for idle.
    public func rgb(_ status: AgentStatus) -> UInt32? {
        hex(status).flatMap(Self.parse) ?? StatusGlyph.rgb(AgentIndicator(status: status))
    }

    /// hasColor is whether `status` has a readable color of its own rather than the default.
    public func hasColor(_ status: AgentStatus) -> Bool { hex(status).flatMap(Self.parse) != nil }

    private func hex(_ status: AgentStatus) -> String? {
        switch status {
        case .active: activeStatusColorHex
        case .blocked: blockedStatusColorHex
        case .completed: completedStatusColorHex
        case .idle: nil
        }
    }

    /// set stores `status`'s color (nil for the default) and shape, the circle stored as nil as macOS's picker does.
    public mutating func set(_ status: AgentStatus, rgb: UInt32?, shape: StatusShape) {
        let hex = rgb.map { String(format: "#%06X", $0) }
        let raw = shape == .circle ? nil : shape.rawValue
        switch status {
        case .active: (activeStatusColorHex, activeStatusShape) = (hex, raw)
        case .blocked: (blockedStatusColorHex, blockedStatusShape) = (hex, raw)
        case .completed: (completedStatusColorHex, completedStatusShape) = (hex, raw)
        case .idle: break
        }
    }

    /// glyph is how `indicator` draws: a per-call color and shape win over these choices. Nil for idle.
    public func glyph(_ indicator: AgentIndicator) -> (rgb: UInt32, character: String)? {
        let explicit = indicator.color.flatMap(Self.parse)
        guard let rgb = explicit ?? rgb(indicator.status) else { return nil }
        return (rgb, StatusGlyph.character(indicator.shape ?? shape(indicator.status)))
    }

    /// stops is whether attention navigation lands on a session in `status`.
    public func stops(_ status: AgentStatus?) -> Bool { Self.stops(status, includesActive: includesActive) }

    public static func stops(_ status: AgentStatus?, includesActive: Bool) -> Bool {
        guard let status else { return false }
        return status.needsAttention || (includesActive && status == .active)
    }

    private static func parse(_ hex: String) -> UInt32? {
        hex.count == 7 && hex.hasPrefix("#") ? UInt32(hex.dropFirst(), radix: 16) : nil
    }
}
