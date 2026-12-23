import agtermCore

extension NativeMenu {
    /// logLevel is the command palette's Log Level…, in no menu; it says the level in effect.
    public static func logLevel(_ current: LogLevel) -> [Entry] {
        var entry = Entry.command(.logLevel)
        entry.help = "agterm-win.log, now \(current.rawValue): \(current.holds)"
        return [entry]
    }
}

extension LogLevel {
    /// holds is what the log keeps at this level.
    var holds: String {
        switch self {
        case .off: "nothing"
        case .error: "errors only"
        case .warn: "warnings and errors"
        case .debug: "also what agterm does"
        case .trace: "everything, reads and updates too"
        }
    }

    static let setID = "ok"

    /// dialog asks for the level, starting on `current`.
    public static func dialog(_ current: LogLevel) -> AppDialog {
        var dialog = AppDialog(title: "Log level", message: "What agterm-win.log keeps until agterm restarts.",
                               buttons: [ControlAskButton(id: setID, label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")],
                               defaultID: setID, cancelID: "cancel")
        dialog.choices = AskChoiceForm(choices: allCases.map { level in
            ControlAskChoice(id: level.rawValue, label: "\(level.rawValue.capitalized): \(level.holds)" + (level == .warn ? " (default)" : ""))
        }, checked: [current.rawValue])
        return dialog
    }

    /// picked is the level `dialog` was answered with; nil once it was cancelled.
    public static func picked(_ answer: AppDialog.Answer) -> LogLevel? {
        answer.buttonID == setID ? answer.choice.flatMap(LogLevel.init(rawValue:)) : nil
    }
}
