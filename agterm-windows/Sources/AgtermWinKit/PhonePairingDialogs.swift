import Foundation
import agtermCore

extension PhonePairingHost {
    /// introduction is the core's first step as an app dialog: Continue makes the code, Cancel ends with none made.
    public var introduction: AppDialog {
        AppDialog(title: L10n.t("phone.pairTitle", ["host": displayName]), message: localizedIntroduction,
                  buttons: [ControlAskButton(id: "continue", label: L10n.t("phone.continue"), hotkey: "c"),
                            ControlAskButton(id: "cancel", label: L10n.t("common.cancel"))],
                  defaultID: "continue", cancelID: "cancel")
    }

    /// displayName is the core's `name` ("this PC", "agterm-server on <server>") in the interface's language.
    public var displayName: String {
        switch self {
        case .local: L10n.t("phone.host.local")
        case .server(let server): L10n.t("phone.host.server", ["server": server])
        }
    }

    /// menuItem is the core's `menuTitle` (Window ▸ Pair Phone and its palette row) in the interface's language.
    public var menuItem: String {
        switch self {
        case .local: L10n.t("menu.command.pairPhone")
        case .server(let server): L10n.t("menu.pairPhoneWith", ["server": server])
        }
    }

    /// localizedIntroduction is the core's `introductionMessage` in the interface's language; English reads the same.
    var localizedIntroduction: String {
        let reach: String, ends: String
        switch self {
        case .local:
            reach = L10n.t("phone.intro.reachLocal")
            ends = L10n.t("phone.intro.endsLocal")
        case .server(let server):
            reach = L10n.t("phone.intro.reachServer")
            ends = L10n.t("phone.intro.endsServer", ["server": server])
        }
        return L10n.t("phone.intro.message", ["host": displayName, "reach": reach, "ends": ends])
    }
}

/// PhonePairingDialogs shows a pairing as app dialogs, so it follows Settings ▸ Interface ▸ Dialog style: one dialog per
/// step (what is paired, the code, the phone's digits, the outcome), each replaced when the flow moves on under it.
@MainActor
public final class PhonePairingDialogs {
    /// Present shows a dialog and returns what takes it down unanswered.
    public typealias Present = (AppDialog, @escaping (AppDialog.Answer) -> Void) -> () -> Void

    private let flow: any PhonePairingFlow
    private let pairing: PhonePairingHost
    private var host: String { pairing.displayName }
    private let present: Present
    private let copy: (String) -> Void
    private let ended: () -> Void
    private var dismiss: (() -> Void)?
    private var shownKey: String?
    /// generation drops the answer of a dialog this replaced: taking it down answers it with no button.
    private var generation = 0
    private var finished = false
    /// problem is why the address typed last could not be used, shown under the code until the next one.
    private var problem: String?
    /// typed is that address, kept in the field
    private var typed: String?

    /// `host` is what the phone is paired with, named in every step's title.
    public init(flow: any PhonePairingFlow, host: PhonePairingHost, present: @escaping Present, copy: @escaping (String) -> Void,
                ended: @escaping () -> Void) {
        self.flow = flow
        pairing = host
        self.present = present
        self.copy = copy
        self.ended = ended
    }

    /// start explains what is paired first; the code is made only on Continue, and Cancel ends with nothing made.
    public func start() {
        put(pairing.introduction) { [weak self] answer in
            guard let self else { return }
            if answer.buttonID == "continue" { begin() } else { finish(made: false) }
        }
    }

    private func begin() {
        flow.changed = { [weak self] in self?.render() }
        render()
        Task { @MainActor in
            await flow.prepare()
            await flow.show(address: "")
        }
    }

    private func render() {
        guard !finished else { return }
        let key = Self.key(flow.step) + (flow.refusedAttempt.map { "\n" + $0 } ?? "") + (flow.hostProblem.map { "\n" + $0.text } ?? "")
        guard key != shownKey else { return }
        show(flow.step, key: key)
    }

    private func show(_ step: PhonePairingStep, key: String) {
        shownKey = key
        put(Self.dialog(step, host: host, address: flow.address, port: flow.port, user: flow.user,
                        problem: Self.notes([flow.refusedAttempt.map { $0 + "; the code still works." }, problem,
                                             step.isLive ? flow.hostProblem?.text : nil]),
                        typed: typed)) { [weak self] answer in
            self?.act(answer, on: step)
        }
    }

    /// put puts `dialog` up in place of the one shown and runs `then` on its answer, unless another replaced it.
    private func put(_ dialog: AppDialog, then: @escaping (AppDialog.Answer) -> Void) {
        generation += 1
        dismiss?()
        dismiss = nil
        let shown = generation
        // from a task: a classic card presented outside the main queue's drain runs before `present` returns, too late
        // to hand back what takes it down
        Task { @MainActor in
            guard shown == generation else { return }
            let dismiss = present(dialog) { [weak self] answer in
                guard let self, shown == generation else { return }
                self.dismiss = nil
                then(answer)
            }
            if shown == generation { self.dismiss = dismiss } else { dismiss() }
        }
    }

    /// act answers a dialog; Update QR makes a code for the address in the field, or says why it cannot.
    private func act(_ answer: AppDialog.Answer, on step: PhonePairingStep) {
        switch (answer.buttonID, step) {
        case ("copy", .issued(let code, _)):
            copy(code.url)
            show(step, key: Self.key(step))
        case ("address", .issued):
            let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard text.isEmpty || PairingAddress.parse(text) != nil else {
                problem = "\(text) is not one IP address or DNS name, with an optional :port."
                typed = text
                return show(step, key: Self.key(step))
            }
            renew(text)
        case ("renew", _):
            renew(flow.address.isEmpty ? "" : PairingAddress.text(host: flow.address, port: flow.port))
        case ("add", .confirming):
            flow.answer(add: true)
        case (_, .confirming):
            flow.answer(add: false)
        default:
            finish()
        }
    }

    private func renew(_ address: String) {
        shownKey = nil
        problem = nil
        typed = nil
        Task { @MainActor in await flow.show(address: address) }
    }

    /// finish takes the dialogs down; `made` is false when nothing was asked of the flow, which then has nothing to close.
    private func finish(made: Bool = true) {
        guard !finished else { return }
        finished = true
        generation += 1
        dismiss?()
        dismiss = nil
        flow.changed = {}
        Task { @MainActor in
            if made { await flow.close() }
            ended()
        }
    }

    // a new code or new digits are a new dialog; the same step redrawn is not
    static func key(_ step: PhonePairingStep) -> String {
        switch step {
        case .preparing: "preparing"
        case .issued(let code, _): "code " + code.url
        case let .confirming(name, digits, _): "confirm \(name) \(digits)"
        case .refused(let reason): "refused " + reason
        case .expired: "expired"
        case .closed: "closed"
        case .declined(let name): "declined " + name
        case .added(let name): "added " + name
        }
    }

    /// `typed` starts the code's address field with an address other than the code's.
    public static func dialog(_ step: PhonePairingStep, host: String, address: String, port: Int, user: String,
                              problem: String? = nil, typed: String? = nil) -> AppDialog {
        let title = L10n.t("phone.pairTitle", ["host": host])
        let cancel = ControlAskButton(id: "cancel", label: L10n.t("common.cancel"))
        let renew = [ControlAskButton(id: "renew", label: L10n.t("phone.newCode"), hotkey: "n"), ControlAskButton(id: "close", label: L10n.t("common.close"))]
        switch step {
        case .preparing:
            return AppDialog(title: title, message: L10n.t("phone.preparing"), buttons: [cancel], defaultID: "cancel", cancelID: "cancel")
        case let .issued(code, expires):
            let buttons = [ControlAskButton(id: "copy", label: L10n.t("phone.copyCode"), hotkey: "c"),
                           ControlAskButton(id: "address", label: L10n.t("phone.updateQR"), hotkey: "u"), cancel]
            let shown = PairingAddress.text(host: address, port: port)
            // the phone may reach the host by a name, address or port it cannot detect (a VPN, a forwarded port's public one)
            var dialog = AppDialog(title: title, message: L10n.t("phone.codeMessage", ["time": clock(expires), "user": user])
                + (problem.map { "\n" + $0 } ?? ""), buttons: buttons, defaultID: "address", cancelID: "cancel",
                field: AskInputForm(mode: .line, value: typed ?? shown, placeholder: L10n.t("phone.addressPlaceholder")))
            dialog.qr = PairingQR.modules(code.url)
            dialog.staleQR = AppDialog.StaleQR(text: shown, notice: L10n.t("phone.staleQR"), disables: ["copy"])
            return dialog
        case let .confirming(name, digits, _):
            return AppDialog(title: L10n.t("phone.asks", ["name": name, "host": host]),
                             message: "\(digits.prefix(3)) \(digits.dropFirst(3))\n\n" + L10n.t("phone.digitsHint"),
                             buttons: [ControlAskButton(id: "add", label: L10n.t("phone.addButton"), hotkey: "a"),
                                       ControlAskButton(id: "decline", label: L10n.t("phone.decline"), hotkey: "d")],
                             defaultID: "add", cancelID: "decline")
        case .added(let name):
            return .notice(L10n.t("phone.added", ["name": name, "host": host]))
        case .refused(let reason):
            return AppDialog(title: "No phone was paired: \(reason).", buttons: renew, defaultID: "close", cancelID: "close")
        case .declined(let name):
            return AppDialog(title: L10n.t("phone.declined", ["name": name]), buttons: renew, defaultID: "close", cancelID: "close")
        case .expired:
            return AppDialog(title: L10n.t("phone.expired"), buttons: renew, defaultID: "renew", cancelID: "close")
        case .closed:
            return AppDialog(title: L10n.t("phone.closed"), buttons: renew,
                             defaultID: "renew", cancelID: "close")
        }
    }

    static func notes(_ lines: [String?]) -> String? {
        let present = lines.compactMap { $0 }
        return present.isEmpty ? nil : present.joined(separator: "\n")
    }

    static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
    }
}
