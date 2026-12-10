import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// Settings ▸ Phones: the phones allowed to reach this PC over ssh, Add Phone… and Remove, as on macOS. They act at once,
/// as Reload and Install do; Save and Cancel keep no phone state.
extension SettingsWindow {
    func addPhones() {
        let model = PhonesModel.live(redeemer: Self.phoneRedeemer)
        phones = model
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 48, 464, 20, id: Control.phonesSshd.rawValue)
        add("BUTTON", "OpenSSH Server Settings\u{2026}", Self.push, 28, 72, 200, 26, id: Control.openSshSettings.rawValue)
        addCaption("Phones", 28, 112, 464)
        add("LISTBOX", "", Int32(LBS_NOTIFY) | Int32(LBS_NOINTEGRALHEIGHT) | Int32(WS_VSCROLL) | Self.tabStop, 28, 136, 464, 196,
            id: Control.phonesList.rawValue, exStyle: Int32(WS_EX_CLIENTEDGE))
        add("BUTTON", "Add Phone\u{2026}", Self.push, 28, 340, 110, 28, id: Control.addPhone.rawValue)
        add("BUTTON", "Remove", Self.push, 146, 340, 92, 28, id: Control.removePhone.rawValue)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 378, 464, 36, id: Control.phonesNote.rawValue)
        add("STATIC", "Remove stops new logins with that phone's key; an open connection ends when the phone closes it.",
            Int32(SS_NOPREFIX), 28, 420, 464, 36)
        model.changed = { [weak self] in self?.showPhones() }
        showPhones()
        Task { @MainActor in await model.refresh() }
    }

    /// showPhones lists the model's phones and its warning and note.
    func showPhones() {
        guard let phones, let list = item(.phonesList) else { return }
        SendMessageW(list, UINT(LB_RESETCONTENT), 0, 0)
        if phones.phones.isEmpty {
            addString("No phones", to: list, message: LB_ADDSTRING)
        }
        for phone in phones.phones {
            addString("\(phone.name)    paired \(PhonesModel.pairedText(phone.paired))", to: list, message: LB_ADDSTRING)
        }
        EnableWindow(list, phones.phones.isEmpty ? false : true)
        EnableWindow(item(.removePhone), false)
        let sshd = phones.unansweredPort.map { "No ssh server answers at 127.0.0.1 port \($0)." } ?? ""
        SetWindowTextW(item(.phonesSshd), Array(sshd.utf16) + [0])
        SetWindowTextW(item(.phonesNote), Array((phones.note ?? "").utf16) + [0])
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
        case Control.removePhone.rawValue:
            let row = Int(SendMessageW(item(.phonesList), UINT(LB_GETCURSEL), 0, 0))
            guard phones.phones.indices.contains(row) else { return true }
            let phone = phones.phones[row]
            Task { @MainActor in await phones.remove(phone) }
        case Control.addPhone.rawValue:
            AddPhoneWindow.show(owner: window, settings: phones)
        case Control.openSshSettings.rawValue:
            _ = ShellExecuteW(window, Array("open".utf16) + [0], Array("ms-settings:optionalfeatures".utf16) + [0], nil, nil, SW_SHOWNORMAL)
        default:
            return false
        }
        return true
    }

    /// phoneRedeemer is the agtermctl a pairing login runs, as a native path: a packaged install's own folder is not
    /// readable by sshd's login, its alias is.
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
