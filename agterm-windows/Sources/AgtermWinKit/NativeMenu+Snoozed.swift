import agtermCore

extension NativeMenu {
    /// SnoozedAction is what a Snoozed list row's submenu does, as a Mac's snoozed row actions menu does.
    public enum SnoozedAction: Equatable, Sendable {
        case open, unsnooze
        case snoozeFor(String)
        case wakeMode(SnoozeWakeMode)

        static let stride = 16

        var offset: Int {
            switch self {
            case .open: 0
            case .unsnooze: 1
            case .snoozeFor(let name): 2 + (SessionSnooze.presets.firstIndex { $0.name == name } ?? 0)
            case .wakeMode(let mode): 2 + SessionSnooze.presets.count + (SnoozeWakeMode.allCases.firstIndex(of: mode) ?? 0)
            }
        }

        init?(offset: Int) {
            let presets = SessionSnooze.presets, modes = SnoozeWakeMode.allCases
            switch offset {
            case 0: self = .open
            case 1: self = .unsnooze
            case 2..<(2 + presets.count): self = .snoozeFor(presets[offset - 2].name)
            case (2 + presets.count)..<(2 + presets.count + modes.count): self = .wakeMode(modes[offset - 2 - presets.count])
            default: return nil
            }
        }
    }

    /// SnoozedRow is a snoozed session as the Snoozed list shows it: the parent hiding it is the owner its Snooze for
    /// and Wake Mode change.
    public struct SnoozedRow: Equatable, Sendable {
        public let title: String
        public let detail: String
        public let editsParent: Bool
        public let wakesParent: Bool
        public let mode: SnoozeWakeMode?

        public init(title: String, detail: String, editsParent: Bool, wakesParent: Bool, mode: SnoozeWakeMode?) {
            self.title = title
            self.detail = detail
            self.editsParent = editsParent
            self.wakesParent = wakesParent
            self.mode = mode
        }
    }

    /// snoozed is the Snoozed button's list: each row a submenu that opens it, unsnoozes it, snoozes it again or sets
    /// its wake mode; a Win32 menu row cannot both run and open a submenu, so Open leads it.
    public static func snoozed(_ rows: [SnoozedRow]) -> [Entry] {
        guard !rows.isEmpty else { return [Entry(title: L10n.t("menu.snoozed.none"), shortcut: "", pick: nil, enabled: false, children: [])] }
        return rows.enumerated().map { index, row in
            let presets = SessionSnooze.presets.map { preset in
                Entry(title: NativeMenu.snoozeDuration(preset.name), shortcut: "", pick: .snoozed(index, .snoozeFor(preset.name)), enabled: true,
                      children: [])
            }
            let modes = SnoozeWakeMode.allCases.map { mode in
                var entry = Entry(title: L10n.t("menu.snoozed.mode.\(mode)"), shortcut: "", pick: .snoozed(index, .wakeMode(mode)), enabled: true, children: [])
                entry.checked = mode == row.mode
                return entry
            }
            return Entry(title: row.title, shortcut: row.detail, pick: nil, enabled: true, children: [
                Entry(title: L10n.t("menu.snoozed.open"), shortcut: "", pick: .snoozed(index, .open), enabled: true, children: []),
                Entry(title: L10n.t(row.wakesParent ? "menu.snoozed.unsnoozeWithParent" : "menu.snoozed.unsnooze"), shortcut: "", pick: .snoozed(index, .unsnooze),
                      enabled: true, children: []),
                .separator,
                Entry(title: L10n.t(row.editsParent ? "menu.snoozed.snoozeParentFor" : "menu.snoozed.snoozeFor"), shortcut: "", pick: nil, enabled: true, children: presets),
                Entry(title: L10n.t(row.editsParent ? "menu.snoozed.parentWakeMode" : "menu.snoozed.wakeMode"), shortcut: "", pick: nil, enabled: true, children: modes),
            ])
        }
    }
}
