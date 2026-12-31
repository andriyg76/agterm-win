import AgtermWinKit
import AgtermWinUI
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Phones: the phones allowed to reach this PC over ssh, Add Phone… and Remove, as on macOS. They act at once,
/// as Reload and Install do; Save and Cancel keep no phone state. The theme switch, the inactivity timer and the Non-standard
/// ssh server (another sshd.exe, its config and port, #625) are settings Save keeps; Add Phone pairs through the server as
/// entered.
extension SettingsWindow {
    func addPhones() {
        let model = PhonesModel.live(redeemer: Self.phoneRedeemer)
        phones = model
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 48, 464, 20, id: Control.phonesSshd.rawValue)
        add("BUTTON", L10n.t("phone.openSshSettings"), Self.push, 28, 72, 200, 26, id: Control.openSshSettings.rawValue)
        // a Non-standard ssh server pairs through another sshd.exe, its own config and port, as on a Mac (#625)
        addCaption(L10n.t("phone.customSshd"), 28, 106, 464)
        let custom = original.pairingSshd
        let enabled = add("BUTTON", L10n.t("phone.customSshdOn"), Self.toggle, 28, 130, 464, 20, id: Control.pairingEnabled.rawValue)
        check(enabled, custom?.enabled == true)
        add("STATIC", L10n.t("phone.program"), Int32(SS_NOPREFIX), 28, 158, 72, 20)
        add("EDIT", custom?.program ?? "", Int32(ES_AUTOHSCROLL) | Self.tabStop, 104, 155, 292, 24, id: Control.pairingProgram.rawValue,
            exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("settings.general.choose"), Self.push, 404, 154, 88, 26, id: Control.choosePairingProgram.rawValue)
        add("STATIC", L10n.t("phone.config"), Int32(SS_NOPREFIX), 28, 188, 72, 20)
        add("EDIT", custom?.config ?? "", Int32(ES_AUTOHSCROLL) | Self.tabStop, 104, 185, 292, 24, id: Control.pairingConfig.rawValue,
            exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("settings.general.choose"), Self.push, 404, 184, 88, 26, id: Control.choosePairingConfig.rawValue)
        add("STATIC", L10n.t("phone.port"), Int32(SS_NOPREFIX), 28, 218, 72, 20)
        add("EDIT", custom?.port ?? "", Int32(ES_NUMBER) | Self.tabStop, 104, 215, 72, 24, id: Control.pairingPort.rawValue,
            exStyle: Int32(WS_EX_CLIENTEDGE))
        add("STATIC", "", Int32(SS_NOPREFIX), 188, 218, 304, 20, id: Control.pairingProblem.rawValue)
        addCaption(L10n.t("settings.tab.phones"), 28, 252, 464)
        add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(LBS_NOINTEGRALHEIGHT) | Int32(WS_VSCROLL) | Self.tabStop, 28, 276, 464, 56,
            id: Control.phonesList.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", L10n.t("phone.add"), Self.push, 28, 340, 110, 28, id: Control.addPhone.rawValue)
        add("BUTTON", L10n.t("phone.remove"), Self.push, 146, 340, 92, 28, id: Control.removePhone.rawValue)
        // enabled while sshd would leave a paired phone with no sessions (#758); the note below says why
        sshdProblem = SshdShell.current()
        EnableWindow(add("BUTTON", L10n.t("phone.copySshdFix"), Self.push, 246, 340, 120, 28, id: Control.copySshdFix.rawValue), sshdProblem?.fix.isEmpty == false)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 374, 464, 32, id: Control.phonesNote.rawValue)
        add("STATIC", L10n.t("phone.removeHint"),
            Int32(SS_NOPREFIX), 28, 408, 464, 32)
        addCaption(L10n.t("settings.tab.appearance"), 28, 448, 464)
        check(add("BUTTON", L10n.t("phone.theme"), Self.toggle, 28, 472, 464, 20, id: Control.phonesTheme.rawValue),
              original.phonesUseTheme)
        addCaption(L10n.t("phone.alerts"), 28, 500, 464)
        add("STATIC", L10n.t("phone.idle"), Int32(SS_NOPREFIX), 28, 528, 120, 20)
        let idle = add("COMBOBOX", "", Self.dropList, 152, 524, 180, 200, id: Control.phoneIdle.rawValue)
        fill(idle, [L10n.t("value.off")] + MacActivity.idleChoices.map { L10n.plural("phone.idleMinutes", count: $0) },
             selected: original.phoneIdleMinutes.flatMap { MacActivity.idleChoices.firstIndex(of: $0) }.map { $0 + 1 })
        add("STATIC", L10n.t("phone.idleHint"),
            Int32(SS_NOPREFIX), 28, 552, 464, 36)
        model.use(custom)
        model.changed = { [weak self] in self?.showPhones() }
        showPhones()
        Task { @MainActor in await model.refresh() }
    }

    /// phonesActivated rechecks a shown sshd warning when the window comes back to the front: starting OpenSSH Server or
    /// fixing sshd's shell happens outside this tab and saves nothing here (umputun/agterm#1404).
    func phonesActivated() {
        guard let phones, item(.phonesList) != nil, phones.unansweredPort != nil || sshdProblem != nil else { return }
        sshdProblem = SshdShell.current()
        EnableWindow(item(.copySshdFix), sshdProblem?.fix.isEmpty == false)
        showPhones()
        Task { @MainActor in await phones.refresh() }
    }

    /// phoneIdleMinutes is the picked inactivity timer; row 0 is Off.
    var phoneIdleMinutes: Int? {
        guard item(.phoneIdle) != nil else { return original.phoneIdleMinutes }
        let picked = row(.phoneIdle)
        return picked > 0 && picked <= MacActivity.idleChoices.count ? MacActivity.idleChoices[picked - 1] : nil
    }

    /// phonesUseTheme is whether phones take this terminal's theme.
    var phonesUseTheme: Bool { item(.phonesTheme) == nil ? original.phonesUseTheme : checked(.phonesTheme) }

    /// showPhones lists the model's phones and its warning and note.
    func showPhones() {
        guard let phones, let list = item(.phonesList) else { return }
        SendMessageW(list, UINT(LB_RESETCONTENT), 0, 0)
        if phones.phones.isEmpty {
            addString(L10n.t("phone.none"), to: list, message: LB_ADDSTRING)
        }
        for phone in phones.phones {
            addString(L10n.t("phone.row", ["name": phone.name, "paired": PhonesModel.pairedText(phone.paired)]), to: list, message: LB_ADDSTRING)
        }
        EnableWindow(list, phones.phones.isEmpty ? false : true)
        EnableWindow(item(.removePhone), false)
        showPairing()
        let sshd = phones.unansweredPort.map { L10n.t("phone.noSshd", ["port": "\($0)"]) } ?? ""
        SetWindowTextW(item(.phonesSshd), Array(sshd.utf16) + [0])
        SetWindowTextW(item(.phonesNote), Array((phones.note ?? sshdProblem?.summary ?? "").utf16) + [0])
    }

    /// pairingSshd is the Non-standard ssh server as entered, nil while it is off and empty.
    var pairingSshd: PairingSshd? {
        guard item(.pairingEnabled) != nil else { return original.pairingSshd }
        let choice = PairingSshd(enabled: checked(item(.pairingEnabled)),
                                 program: text(.pairingProgram).trimmingCharacters(in: .whitespaces),
                                 config: text(.pairingConfig).trimmingCharacters(in: .whitespaces),
                                 port: text(.pairingPort).trimmingCharacters(in: .whitespaces))
        return choice == PairingSshd() ? nil : choice
    }

    /// showPairing enables the Non-standard ssh server's fields while it is on, says why an invalid choice cannot be
    /// used, and disables Add Phone until it can, as macOS agterm's Phones tab does.
    func showPairing() {
        let choice = pairingSshd
        let on = choice?.enabled == true
        for control in [Control.pairingProgram, .choosePairingProgram, .pairingConfig, .choosePairingConfig, .pairingPort] {
            EnableWindow(item(control), on ? true : false)
        }
        var problem = ""
        if case .invalid(let why) = (choice ?? PairingSshd()).resolved { problem = why }
        SetWindowTextW(item(.pairingProblem), Array(problem.utf16) + [0])
        EnableWindow(item(.addPhone), problem.isEmpty ? true : false)
    }

    /// pairingChanged takes a settled choice: the model pairs through it and probes its port again.
    private func pairingChanged() {
        showPairing()
        guard let phones, phones.use(pairingSshd) == nil else { return }
        Task { @MainActor in await phones.refresh() }
    }

    /// choosePairingFile fills `field` from the file picker, opening in the folder of what it holds.
    private func choosePairingFile(_ field: Control, title: String, kind: String, pattern: String) {
        let current = text(field)
        let start = current.isEmpty ? "" : (current as NSString).deletingLastPathComponent
        var path = [UInt16](repeating: 0, count: 32768)
        guard nt_pick_file(UnsafeMutableRawPointer(window), Array(title.utf16) + [0], Array(start.utf16) + [0], Array(kind.utf16) + [0],
                           Array(pattern.utf16) + [0], &path, Int32(path.count)) == 1 else { return }
        SetWindowTextW(item(field), Array(path.prefix { $0 != 0 }) + [0])
        pairingChanged()
    }

    /// phonesCommand answers Phones' controls; false for another section's.
    func phonesCommand(_ id: Int32, notification: Int32) -> Bool {
        guard let phones else { return false }
        switch id {
        case Control.phonesList.rawValue:
            if notification == LBN_SELCHANGE {
                let row = Int(SendMessageW(item(.phonesList), UINT(LB_GETCURSEL), 0, 0))
                EnableWindow(item(.removePhone), phones.phones.indices.contains(row) ? true : false)
            }
        case Control.copySshdFix.rawValue:
            if let fix = sshdProblem?.fix { NativeTerminal.writeClipboard(Array(fix.utf16) + [0], owner: window) }
        case Control.removePhone.rawValue:
            let row = Int(SendMessageW(item(.phonesList), UINT(LB_GETCURSEL), 0, 0))
            guard phones.phones.indices.contains(row) else { return true }
            let phone = phones.phones[row]
            Task { @MainActor in await phones.remove(phone) }
        case Control.addPhone.rawValue:
            // the sheet pairs through the choice as it stands when it opens, as on a Mac
            if let problem = phones.use(pairingSshd) {
                phones.note = "Add Phone cannot use the Non-standard ssh server: \(problem)."
                return true
            }
            // what the phone is paired with comes first, as in Window ▸ Pair Phone (#848)
            AppDialogs.present(PhonePairingHost.thisPC.introduction, owner: window) { [weak self] answer in
                guard let self, answer.buttonID == "continue" else { return }
                AddPhoneWindow.show(owner: window, flow: AddPhoneModel(settings: phones))
            }
        case Control.pairingEnabled.rawValue where notification == BN_CLICKED:
            pairingChanged()
        case Control.pairingProgram.rawValue, Control.pairingConfig.rawValue, Control.pairingPort.rawValue:
            // the fields check as they change and probe once an edit settles, when focus leaves them
            if notification == EN_CHANGE { showPairing() } else if notification == EN_KILLFOCUS { pairingChanged() }
        case Control.choosePairingProgram.rawValue where notification == BN_CLICKED:
            choosePairingFile(.pairingProgram, title: L10n.t("phone.chooseProgram"), kind: L10n.t("phone.programs"), pattern: "*.exe")
        case Control.choosePairingConfig.rawValue where notification == BN_CLICKED:
            choosePairingFile(.pairingConfig, title: L10n.t("phone.chooseConfig"), kind: "", pattern: "")
        case Control.openSshSettings.rawValue:
            _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("ms-settings:optionalfeatures".utf16) + [0], nil, nil, SW_SHOWNORMAL)
        default:
            return false
        }
        return true
    }

    /// phoneRedeemer is the agtermctl an ssh login runs (a phone's pairing, a relayed pane's attach), as a native path:
    /// a packaged install's own folder is not readable by sshd's login, its alias is.
    static var phoneRedeemer: String? {
        let executableFolder = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).deletingLastPathComponent()
        if executableFolder.path.contains("WindowsApps") {
            guard let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"], !local.isEmpty else { return nil }
            return local + "\\Microsoft\\WindowsApps\\agtermctl.exe"
        }
        let tool = executableFolder.appendingPathComponent("agtermctl.exe")
        guard FileManager.default.fileExists(atPath: tool.path) else { return nil }
        return tool.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? tool.path
    }
}
