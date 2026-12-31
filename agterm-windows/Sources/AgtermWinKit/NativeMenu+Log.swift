import agtermCore

extension NativeMenu {
    /// logLevel is the command palette's Log Level…, in no menu; it says the level in effect.
    public static func logLevel(_ current: LogLevel) -> [Entry] {
        var entry = Entry.command(.logLevel)
        entry.help = L10n.t("menu.logLevel.help", ["level": current.rawValue, "holds": current.holds])
        return [entry]
    }
}

extension LogLevel {
    /// holds is what the log keeps at this level.
    var holds: String {
        switch self {
        case .off: L10n.t("menu.logLevel.holds.off")
        case .error: L10n.t("menu.logLevel.holds.error")
        case .warn: L10n.t("menu.logLevel.holds.warn")
        case .debug: L10n.t("menu.logLevel.holds.debug")
        case .trace: L10n.t("menu.logLevel.holds.trace")
        }
    }

    static let setID = "ok"

    /// dialog asks for the level, starting on `current`.
    public static func dialog(_ current: LogLevel) -> AppDialog {
        var dialog = AppDialog(title: L10n.t("menu.logLevel.title"), message: L10n.t("menu.logLevel.message"),
                               buttons: [ControlAskButton(id: setID, label: L10n.t("common.ok")), ControlAskButton(id: "cancel", label: L10n.t("common.cancel"))],
                               defaultID: setID, cancelID: "cancel")
        dialog.choices = AskChoiceForm(choices: allCases.map { level in
            ControlAskChoice(id: level.rawValue, label: L10n.t(level == .warn ? "menu.logLevel.choiceDefault" : "menu.logLevel.choice", ["level": level.rawValue.capitalized, "holds": level.holds]))
        }, checked: [current.rawValue])
        return dialog
    }

    /// picked is the level `dialog` was answered with; nil once it was cancelled.
    public static func picked(_ answer: AppDialog.Answer) -> LogLevel? {
        answer.buttonID == setID ? answer.choice.flatMap(LogLevel.init(rawValue:)) : nil
    }
}
