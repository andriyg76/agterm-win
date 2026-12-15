import Foundation
import agtermCore

/// PhonePairingDialogs shows a pairing as app dialogs, so it follows Settings ▸ Interface ▸ Dialog style: one dialog per
/// step (the code, the phone's digits, the outcome), each replaced when the flow moves on under it.
@MainActor
public final class PhonePairingDialogs {
    /// Present shows a dialog and returns what takes it down unanswered.
    public typealias Present = (AppDialog, @escaping (AppDialog.Answer) -> Void) -> () -> Void

    private let flow: any PhonePairingFlow
    private let host: String
    private let present: Present
    private let copy: (String) -> Void
    private let ended: () -> Void
    private var dismiss: (() -> Void)?
    private var shownKey: String?
    /// generation drops the answer of a dialog this replaced: taking it down answers it with no button.
    private var generation = 0
    private var finished = false

    /// `host` names the machine in the titles: a server's name, or "this PC".
    public init(flow: any PhonePairingFlow, host: String, present: @escaping Present, copy: @escaping (String) -> Void,
                ended: @escaping () -> Void) {
        self.flow = flow
        self.host = host
        self.present = present
        self.copy = copy
        self.ended = ended
    }

    public func start() {
        flow.changed = { [weak self] in self?.render() }
        render()
        Task { @MainActor in
            await flow.prepare()
            await flow.show(address: "")
        }
    }

    private func render() {
        guard !finished else { return }
        let key = Self.key(flow.step)
        guard key != shownKey else { return }
        show(flow.step, key: key)
    }

    private func show(_ step: PhonePairingStep, key: String) {
        generation += 1
        dismiss?()
        shownKey = key
        let shown = generation
        dismiss = nil
        let dialog = Self.dialog(step, host: host, address: flow.address, port: flow.port, user: flow.user,
                                 otherAddress: flow.addresses.count > 1)
        // from a task: a classic card presented outside the main queue's drain runs before `present` returns, too late
        // to hand back what takes it down
        Task { @MainActor in
            guard shown == generation else { return }
            let dismiss = present(dialog) { [weak self] answer in
                guard let self, shown == generation else { return }
                self.dismiss = nil
                act(answer.buttonID, on: step)
            }
            if shown == generation { self.dismiss = dismiss } else { dismiss() }
        }
    }

    private func act(_ button: String?, on step: PhonePairingStep) {
        switch (button, step) {
        case ("copy", .issued(let code, _)):
            copy(code.url)
            show(step, key: Self.key(step))
        case ("address", _):
            let addresses = flow.addresses
            let next = addresses.firstIndex(of: flow.address).map { addresses[($0 + 1) % addresses.count] } ?? ""
            renew(next)
        case ("renew", _):
            renew(flow.address)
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
        Task { @MainActor in await flow.show(address: address) }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        generation += 1
        dismiss?()
        dismiss = nil
        flow.changed = {}
        Task { @MainActor in
            await flow.close()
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

    public static func dialog(_ step: PhonePairingStep, host: String, address: String, port: Int, user: String,
                              otherAddress: Bool) -> AppDialog {
        let title = "Pair a phone with \(host)"
        let cancel = ControlAskButton(id: "cancel", label: "Cancel")
        let renew = [ControlAskButton(id: "renew", label: "New Code", hotkey: "n"), ControlAskButton(id: "close", label: "Close")]
        switch step {
        case .preparing:
            return AppDialog(title: title, message: "Preparing the code\u{2026}", buttons: [cancel], defaultID: "cancel", cancelID: "cancel")
        case let .issued(code, expires):
            var buttons = [ControlAskButton(id: "copy", label: "Copy Code", hotkey: "c")]
            if otherAddress { buttons.append(ControlAskButton(id: "address", label: "Other Address", hotkey: "o")) }
            buttons.append(cancel)
            var dialog = AppDialog(title: title, message: """
                In the agterm app on the iPhone, tap Add a host and scan this code.
                It dials \(address) port \(port) as \(user).
                It expires at \(clock(expires)) and works once. Anyone who scans it before then can add a phone to your account.
                """, buttons: buttons, defaultID: "cancel", cancelID: "cancel")
            dialog.qr = PairingQR.modules(code.url)
            return dialog
        case let .confirming(name, digits, _):
            return AppDialog(title: "\(name) asks to pair with \(host)",
                             message: "\(digits.prefix(3)) \(digits.dropFirst(3))\n\nAdd it only if the phone shows these digits.",
                             buttons: [ControlAskButton(id: "add", label: "Add Phone", hotkey: "a"), ControlAskButton(id: "decline", label: "Decline", hotkey: "d")],
                             defaultID: "add", cancelID: "decline")
        case .added(let name):
            return .notice("\(name) was added. It can now open your sessions on \(host).")
        case .refused(let reason):
            return .notice("No pairing code: \(reason).")
        case .declined(let name):
            return AppDialog(title: "\(name) was not added.", buttons: renew, defaultID: "close", cancelID: "close")
        case .expired:
            return AppDialog(title: "This code expired, and no phone was added with it.", buttons: renew, defaultID: "renew", cancelID: "close")
        case .closed:
            return AppDialog(title: "This code can no longer be used, and no phone was added with it.", buttons: renew,
                             defaultID: "renew", cancelID: "close")
        }
    }

    static func clock(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened))
    }
}
