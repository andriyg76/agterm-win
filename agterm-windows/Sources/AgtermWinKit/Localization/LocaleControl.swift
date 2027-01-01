import agtermCore

/// LocaleControl is the host-free side of `app.language` and `locale.list`.
public enum LocaleControl {
    public enum Choice: Equatable, Sendable {
        /// system follows Windows' language; Settings stores it as no tag.
        case system
        case tag(String)
        case invalid(String)
    }

    /// choice reads `app.language`'s argument: `system`, or a manifest tag in any case, answered as the manifest spells it.
    public static func choice(_ mode: String?, manifest: LocaleManifest) -> Choice {
        let mode = mode ?? ""
        if mode.lowercased() == "system" { return .system }
        guard let entry = manifest.entry(mode) else {
            return .invalid("unknown language: \(mode) (agtermctl locale list names the bundled ones)")
        }
        return .tag(entry.tag)
    }

    public static func list(_ manifest: LocaleManifest, active: String) -> [ControlLocale] {
        manifest.locales.map {
            ControlLocale(tag: $0.tag, parent: $0.parent, endonym: $0.endonym, tier: $0.tier.rawValue, overlay: $0.isOverlay,
                          active: $0.tag.caseInsensitiveCompare(active) == .orderedSame)
        }
    }
}
