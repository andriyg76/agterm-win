import Foundation
import agtermCore

extension PhonePairingHost {
    /// introduction is the core's first step as an app dialog: Continue makes the code, Cancel ends with none made.
    public var introduction: AppDialog {
        AppDialog(title: introductionTitle, message: introductionMessage,
                  buttons: [ControlAskButton(id: "continue", label: "Continue", hotkey: "c"), ControlAskButton(id: "cancel", label: "Cancel")],
                  defaultID: "continue", cancelID: "cancel")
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
    private var host: String { pairing.name }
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
        let title = "Pair a phone with \(host)"
        let cancel = ControlAskButton(id: "cancel", label: "Cancel")
        let renew = [ControlAskButton(id: "renew", label: "New Code", hotkey: "n"), ControlAskButton(id: "close", label: "Close")]
        switch step {
        case .preparing:
            return AppDialog(title: title, message: "Preparing the code\u{2026}", buttons: [cancel], defaultID: "cancel", cancelID: "cancel")
        case let .issued(code, expires):
            let buttons = [ControlAskButton(id: "copy", label: "Copy Code", hotkey: "c"),
                           ControlAskButton(id: "address", label: "Update QR", hotkey: "u"), cancel]
            let shown = PairingAddress.text(host: address, port: port)
            // the phone may reach the host by a name, address or port it cannot detect (a VPN, a forwarded port's public one)
            var dialog = AppDialog(title: title, message: """
                In the agterm app on the iPhone, tap Add a host and scan this code.
                It expires at \(clock(expires)) and works once. Anyone who scans it before then can add a phone to your account.
                It dials the address below as \(user). If the phone reaches this host by another name, address or port, type it as host or host:port and press Update QR.
                """ + (problem.map { "\n" + $0 } ?? ""), buttons: buttons, defaultID: "address", cancelID: "cancel",
                field: AskInputForm(mode: .line, value: typed ?? shown, placeholder: "host or host:port"))
            dialog.qr = PairingQR.modules(code.url)
            dialog.staleQR = AppDialog.StaleQR(text: shown, notice: "Press Update QR for a code for this address.", disables: ["copy"])
            return dialog
        case let .confirming(name, digits, _):
            return AppDialog(title: "\(name) asks to pair with \(host)",
                             message: "\(digits.prefix(3)) \(digits.dropFirst(3))\n\nAdd it only if the phone shows these digits.",
                             buttons: [ControlAskButton(id: "add", label: "Add Phone", hotkey: "a"), ControlAskButton(id: "decline", label: "Decline", hotkey: "d")],
                             defaultID: "add", cancelID: "decline")
        case .added(let name):
            return .notice("\(name) was added. It can now open your sessions on \(host).")
        case .refused(let reason):
            return AppDialog(title: "No phone was paired: \(reason).", buttons: renew, defaultID: "close", cancelID: "close")
        case .declined(let name):
            return AppDialog(title: "\(name) was not added.", buttons: renew, defaultID: "close", cancelID: "close")
        case .expired:
            return AppDialog(title: "This code expired, and no phone was added with it.", buttons: renew, defaultID: "renew", cancelID: "close")
        case .closed:
            return AppDialog(title: "This code can no longer be used, and no phone was added with it.", buttons: renew,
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
