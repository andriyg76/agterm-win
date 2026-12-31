import Foundation
import agtermCore

/// AppDialog is one of agterm's own short dialogs, drawn as Settings ▸ Interface ▸ Dialog style says: the classic card or
/// an ask over the window's content. Both answer by `AskNavigation`'s rules: Enter takes `defaultID`, Esc and the close
/// box take `cancelID` (nothing when it is nil), and `destructiveID` is marked.
public struct AppDialog: Equatable, Sendable {
    /// Link is a button that opens `target` and keeps the dialog up (About's site, GitHub and licenses).
    public struct Link: Equatable, Sendable {
        public let label: String
        public let target: String

        public init(label: String, target: String) {
            self.label = label
            self.target = target
        }
    }

    /// caption is the classic card's title bar text.
    public var caption: String
    public var title: String
    public var message: String?
    public var buttons: [ControlAskButton]
    public var defaultID: String?
    public var cancelID: String?
    public var destructiveID: String?
    /// check is the label of a check box under the buttons ("Don't ask again"); the answer's `checked` is its state.
    public var check: String?
    /// field is a one-line text field above the buttons, starting with its value; the answer's `text` is its content.
    public var field: AskInputForm?
    /// secret masks `field` (#588): it starts empty, nothing can be copied out of it, and its text is sealed by the app
    /// as the dialog is answered, never put in the answer's `text`, a draft or the log.
    public var secret = false
    /// fieldName is the field's accessible name when the title does not say what it holds (ssh's prompt).
    public var fieldName: String?
    /// secretTyped is what a secret field's draft holds while something is typed in it.
    public static let secretTyped = "\u{2022}"
    /// choices is a radio list above the buttons; the answer's `choice` is the selected id.
    public var choices: AskChoiceForm?
    /// hasDefault false leaves every button unhighlighted, so Enter answers nothing until one is chosen.
    public var hasDefault = true
    public var links: [Link]
    /// qr is a QR code's modules, dark as true, drawn black on white between the title and the message.
    public var qr: [[Bool]]?
    /// staleQR ties `qr` to the field's text it was made for.
    public var staleQR: StaleQR?
    /// rows are form rows under the message; the answer's `rows` holds their values by id.
    public var rows: [Row] = []
    public var placement = Placement.center
    /// alert is a line drawn red under the message, as "That passphrase did not work".
    public var alert: String?
    /// footnote is dim text at the left of the buttons, as "Step 1 of 4".
    public var footnote: String?
    /// focusRow is the id of the row that starts with the keyboard, as when a step is drawn again in the other style.
    public var focusRow: String?
    /// messageBoxIDs gives the classic card's OK and Cancel the command ids `MessageBoxW` gives them, which the
    /// integration tests send; other buttons are numbered from 100.
    public var messageBoxIDs = false

    public init(caption: String = "agterm", title: String, message: String? = nil, buttons: [ControlAskButton],
                defaultID: String? = nil, cancelID: String? = nil, destructiveID: String? = nil, check: String? = nil,
                field: AskInputForm? = nil, links: [Link] = []) {
        self.caption = caption
        self.title = title
        self.message = message
        self.buttons = buttons
        self.defaultID = defaultID
        self.cancelID = cancelID
        self.destructiveID = destructiveID
        self.check = check
        self.field = field
        self.links = links
    }

    /// confirm is a destructive OK/Cancel question: Cancel is the default and what Esc picks, as `MB_DEFBUTTON2` was.
    public static func confirm(_ question: String, action: String = "OK", caption: String = "agterm") -> AppDialog {
        var dialog = AppDialog(caption: caption, title: question,
                               buttons: [ControlAskButton(id: "ok", label: action), ControlAskButton(id: "cancel", label: "Cancel")],
                               defaultID: "cancel", cancelID: "cancel", destructiveID: "ok")
        dialog.messageBoxIDs = true
        return dialog
    }

    /// detachOrTerminate asks how to close `name` on server `host`, as a Mac's remote window does: Detach hides it here and
    /// keeps it running, Terminate ends it there, and a non-nil `terminateBlocked` says why Terminate is not offered.
    public static func detachOrTerminate(_ name: String, host: String, terminateBlocked: String?, undoable: Bool) -> AppDialog {
        let terminate = terminateBlocked ?? (undoable
            ? "Terminate ends it on \(host) for every computer showing it; Reopen Closed Item brings it back for a few seconds."
            : "Terminate ends it on \(host) for every computer showing it, with no undo.")
        var buttons = [ControlAskButton(id: "detach", label: "Detach")]
        if terminateBlocked == nil { buttons.append(ControlAskButton(id: "terminate", label: "Terminate")) }
        buttons.append(ControlAskButton(id: "cancel", label: "Cancel"))
        return AppDialog(title: "Close \(name) on \(host)?",
                         message: "Detach hides it on this computer and leaves it running on \(host); Session > Remote > Detached Sessions brings it back. "
                             + terminate,
                         buttons: buttons, defaultID: "detach", cancelID: "cancel", destructiveID: terminateBlocked == nil ? "terminate" : nil)
    }

    /// notice is an OK-only message; Enter and Esc both close it.
    public static func notice(_ text: String, caption: String = "agterm") -> AppDialog {
        var dialog = AppDialog(caption: caption, title: text, buttons: [ControlAskButton(id: "ok", label: "OK")], defaultID: "ok", cancelID: "ok")
        dialog.messageBoxIDs = true
        return dialog
    }

    /// prompt asks for one line of text, starting from `initial`; OK is the default, Esc cancels.
    public static func prompt(caption: String, label: String, initial: String) -> AppDialog {
        var dialog = AppDialog(caption: caption, title: label,
                               buttons: [ControlAskButton(id: "ok", label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")],
                               defaultID: "ok", cancelID: "cancel", field: AskInputForm(mode: .line, value: initial))
        dialog.messageBoxIDs = true
        return dialog
    }

    /// StaleQR is a QR made for the field's `text`: while the field holds other text, `notice` stands in its place and
    /// the buttons `disables` names are disabled.
    public struct StaleQR: Equatable, Sendable {
        public let text: String
        public let notice: String
        public let disables: [String]

        public init(text: String, notice: String, disables: [String]) {
            self.text = text
            self.notice = notice
            self.disables = disables
        }
    }

    /// isStale is whether the field's `text` (its starting value for nil) is not the one the QR was made for.
    public func isStale(_ text: String?) -> Bool {
        guard qr != nil, let staleQR else { return false }
        return (text ?? field?.value ?? "") != staleQR.text
    }

    /// enabled is whether the button at `index` of `buttons` can answer while the field holds `text`.
    public func enabled(_ index: Int, text: String?) -> Bool {
        // a secret field's draft holds only whether something is typed, never the text
        if secret, buttons.indices.contains(index), buttons[index].id == defaultID { return !(text ?? "").isEmpty }
        guard buttons.indices.contains(index), let staleQR, staleQR.disables.contains(buttons[index].id) else { return true }
        return !isStale(text)
    }

    // MARK: the classic card

    /// defaultIndex is -1 for a dialog without a default.
    public var defaultIndex: Int { hasDefault ? defaultID.flatMap(index(of:)) ?? 0 : -1 }
    /// cancelIndex is -1 when Esc and the close box pick nothing, which the card then refuses.
    public var cancelIndex: Int { cancelID.flatMap(index(of:)) ?? -1 }
    public var destructiveIndex: Int { destructiveID.flatMap(index(of:)) ?? -1 }

    private func index(of id: String) -> Int? { buttons.firstIndex { $0.id == id } }

    /// classicIDs are the card's command ids, nil to number them from 100.
    public var classicIDs: [Int32]? {
        guard messageBoxIDs else { return nil }
        return buttons.enumerated().map { index, button in
            switch button.id {
            case "ok": 1  // IDOK
            case "cancel": 2  // IDCANCEL
            default: Int32(100 + index)
            }
        }
    }

    /// classicAnswer is the card's answer: the button at `picked`, or a dismissal for an index out of range.
    public func classicAnswer(picked: Int, checked: Bool = false, text: String? = nil, choice: Int = -1, rowValues: [Int] = []) -> Answer {
        guard buttons.indices.contains(picked) else { return Answer(buttonID: nil) }
        let options = choices?.choices ?? []
        return Answer(buttonID: buttons[picked].id, checked: checked, text: field == nil ? nil : text,
                      choice: options.indices.contains(choice) ? options[choice].id : nil,
                      rows: Dictionary(zip(rows.map(\.id), rowValues), uniquingKeysWith: { first, _ in first }))
    }

    /// classicChoice is the index of the radio item the card starts with checked, -1 for none.
    public var classicChoice: Int {
        guard let choices else { return -1 }
        return choices.checked.first.flatMap { id in choices.choices.firstIndex { $0.id == id } } ?? 0
    }

    // MARK: the terminal style

    static let checkID = "check"
    static let linkPrefix = "link:"

    /// ask is the dialog in the window modal slot: links first as buttons that keep it up, then `buttons`; the check box
    /// is a one-item list.
    public func ask(id: String) -> PendingAsk {
        let linkButtons = links.enumerated().map { ControlAskButton(id: Self.linkPrefix + String($0.offset), label: $0.element.label) }
        let form: AskForm? = if let field {
            .input(field)
        } else if let choices {
            .choices(choices)
        } else if let check {
            .choices(AskChoiceForm(choices: [ControlAskChoice(id: Self.checkID, label: check)], multiple: true))
        } else {
            nil
        }
        return PendingAsk(id: id, title: title, message: message, buttons: linkButtons + buttons, defaultID: hasDefault ? defaultID : nil,
                          destructiveID: destructiveID, style: .terminal, align: .right, form: form, cancelID: cancelID)
    }

    /// enabled is whether the ask's button at `index`, after the links, can answer while the field holds `text`.
    public func enabled(askButton index: Int, text: String?) -> Bool { enabled(index - links.count, text: text) }

    /// link is the target the ask's button at `index` opens instead of answering, nil for an answering button.
    public func link(atAskButton index: Int) -> String? {
        links.indices.contains(index) ? links[index].target : nil
    }

    /// answer reads the slot's result: a button by id, Esc as `cancelID`, an administrative cancel as a dismissal.
    public func answer(_ result: ControlAskResult, rows values: [String: Int] = [:]) -> Answer {
        switch result.result {
        case .answered:
            guard let id = result.id, buttons.contains(where: { $0.id == id }) else { return Answer(buttonID: nil) }
            return Answer(buttonID: id, checked: choices == nil && result.selected?.contains(Self.checkID) == true,
                          text: field == nil ? nil : result.text, choice: choices == nil ? nil : result.selected?.first, rows: values)
        case .escaped: return Answer(buttonID: cancelID)
        case .pending, .cancelled: return Answer(buttonID: nil)
        }
    }

    /// Answer is what the user picked: `buttonID` nil when the dialog went with no answer (Esc without a cancel button,
    /// or the window closed under it).
    public struct Answer: Equatable, Sendable {
        public let buttonID: String?
        public let checked: Bool
        public let text: String?
        public let choice: String?
        /// rows are the rows' values by id as they were answered, empty for a dismissal.
        public let rows: [String: Int]

        public init(buttonID: String?, checked: Bool = false, text: String? = nil, choice: String? = nil, rows: [String: Int] = [:]) {
            self.buttonID = buttonID
            self.checked = checked
            self.text = text
            self.choice = choice
            self.rows = rows
        }
    }
}
