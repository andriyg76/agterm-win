import AgtermWinKit
import Foundation
import NativeShim
import WinSDK
import agtermCore

/// App dialogs, drawn as Settings ▸ Interface ▸ Dialog style says (#311): the classic card, or an ask over the content of
/// the window they belong to. Settings has no content area of its own, so its dialogs and those with no agterm window
/// stay classic.
extension NativeShell {
    /// present shows `dialog` and runs `then` once it is answered. A minimized window is restored first, so the dialog is
    /// never out of sight.
    func present(_ dialog: AppDialog, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        _ = presentDismissible(dialog, then: then)
    }

    /// presentDismissible is `present` that returns what takes the dialog down unanswered, `then` running with no button.
    func presentDismissible(_ dialog: AppDialog, then: @escaping (AppDialog.Answer) -> Void) -> () -> Void {
        guard settings.interface.dialog == .terminal, let window else {
            let owner = window
            let token = AppDialogs.nextToken()
            let card = AppDialogs.Dismissal()
            MainQueue.modal {
                then(card.dismissed ? AppDialog.Answer(buttonID: nil) : AppDialogs.classic(dialog, owner: owner, token: token))
            }
            return {
                card.dismissed = true
                nt_ask_dialog_close(token)
            }
        }
        if IsIconic(window) { ShowWindow(window, SW_RESTORE) }
        let run = appDialogs.enqueue(dialog, controller: pickController, open: { AppDialogs.open($0, owner: window) }, then: then)
        interactionsChanged(follow: false)
        return { [weak self] in
            guard let self else { return }
            appDialogs.dismiss(run)
            interactionsChanged(follow: false)
        }
    }

    /// windowSlot is what the window modal slot shows: the app dialog in it, else a control ask.
    var windowSlot: NativeAsk.Slot {
        appDialogs.shown.map(NativeAsk.Slot.app) ?? .window(pickController)
    }
}

@MainActor
enum AppDialogs {
    /// present shows `dialog` over the agterm window `owner` sits in, else as the classic card.
    static func present(_ dialog: AppDialog, owner: HWND?, then: @escaping (AppDialog.Answer) -> Void = { _ in }) {
        let root = owner.flatMap { GetAncestor($0, UINT(GA_ROOT)) }
        if let root, let shell = NativeApp.shells.first(where: { $0.window == root }) {
            shell.present(dialog, then: then)
        } else {
            MainQueue.modal { then(classic(dialog, owner: owner)) }
        }
    }

    /// Dismissal marks a card taken down before its turn to open came.
    final class Dismissal {
        var dismissed = false
    }

    private static var tokens: Int32 = 0

    /// nextToken names a card for `nt_ask_dialog_close`; 0 names none.
    static func nextToken() -> Int32 {
        tokens = tokens == Int32.max ? 1 : tokens + 1
        return tokens
    }

    /// classic runs `dialog` as the modal card; `token` lets `nt_ask_dialog_close` take it down unanswered.
    static func classic(_ dialog: AppDialog, owner: HWND?, token: Int32 = 0) -> AppDialog.Answer {
        let labels = dialog.buttons.map { Array($0.label.utf16) + [0] }
        let check = dialog.check.map { Array($0.utf16) + [0] }
        let field = dialog.field.map { Array($0.value.utf16) + [0] }
        // a title alone is the card's text, as MessageBoxW shows it and the integration tests read it
        let instruction = dialog.message == nil ? nil : Array(dialog.title.utf16) + [0]
        let content = Array((dialog.message ?? dialog.title).utf16) + [0]
        var text = [UInt16](repeating: 0, count: 1024)
        var checked: Int32 = 0
        let classicIDs = dialog.classicIDs
        let choices = (dialog.choices?.choices ?? []).map { Array($0.label.utf16) + [0] }
        var choice = Int32(dialog.classicChoice)
        let qr = dialog.qr ?? []
        let modules = qr.flatMap { $0.map { UInt8($0 ? 1 : 0) } }
        let qrText = dialog.staleQR.map { Array($0.text.utf16) + [0] }
        let qrNotice = dialog.staleQR.map { Array($0.notice.utf16) + [0] }
        let staleButtons = dialog.buttons.indices.reduce(UInt32(0)) { mask, index in
            dialog.staleQR?.disables.contains(dialog.buttons[index].id) == true ? mask | 1 << UInt32(index) : mask
        }
        let picked = modules.withUnsafeBufferPointer { qrModules in withWideStrings(labels) { buttons in
            // an empty array may lend no base address, and the card ignores a list of count 0
            withWideStrings(choices.isEmpty ? [[0]] : choices) { choiceLabels in
                withOptionalWide(check) { check in
                    withOptionalWide(field) { field in
                        withOptionalWide(instruction) { instruction in withOptionalWide(qrText) { qrText in withOptionalWide(qrNotice) { qrNotice in
                            withOptionalIDs(classicIDs) { ids in
                                nt_ask_dialog(UnsafeMutableRawPointer(owner), Array(dialog.caption.utf16) + [0], instruction,
                                              content, buttons, ids, Int32(labels.count), Int32(dialog.defaultIndex),
                                              Int32(dialog.cancelIndex), Int32(dialog.destructiveIndex), check, &checked, field, &text,
                                              Int32(text.count), choiceLabels, Int32(choices.count), &choice,
                                              modules.isEmpty ? nil : qrModules.baseAddress, Int32(qr.count), qrText, qrNotice,
                                              staleButtons, token)
                            }
                        } } }
                    }
                }
            }
        } }
        return dialog.classicAnswer(picked: Int(picked), checked: checked != 0, text: String(decodingCString: text, as: UTF16.self),
                                    choice: Int(choice))
    }

    /// open opens a link target, a URL or a path, as the classic card's link buttons do.
    static func open(_ target: String, owner: HWND?) {
        _ = ShellExecuteW(owner, Array("open".utf16) + [0], Array(target.utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }

    private static func withOptionalIDs<Result>(_ ids: [Int32]?, _ body: (UnsafePointer<Int32>?) -> Result) -> Result {
        guard let ids else { return body(nil) }
        return ids.withUnsafeBufferPointer { body($0.baseAddress) }
    }

    private static func withOptionalWide<Result>(_ text: [UInt16]?, _ body: (UnsafePointer<UInt16>?) -> Result) -> Result {
        guard let text else { return body(nil) }
        return text.withUnsafeBufferPointer { body($0.baseAddress) }
    }
}

extension NativeShell {
    func continueOnboarding() {
        guard let completed = NativeApp.settings.lastOnboardingStep,
              let step = OnboardingStep.next(after: completed, hooksOn: OnboardingStep.shouldInstallHooks(
                  progress: completed, choice: NativeApp.settings.installAgentHooks)) else { return }
        switch step {
        case .agents: showWelcome()
        case .system: showSystemStep()
        }
    }

    /// showSystemStep offers agterm as Windows' default terminal and as the ssh:// links' handler, with the same
    /// registrations Settings ▸ SSH and Settings ▸ System make, so either is undone there. Nothing is ticked in advance; Not now changes
    /// nothing and still marks the step done.
    private func showSystemStep() {
        let isolated = Keys.isolatedState != nil
        let terminal = DefaultTerminal.state
        let links = SshLinkHandler.state
        let offerTerminal = terminal != .agterm && terminal.canChoose
        let offerLinks = links == .off
        var buttons: [ControlAskButton] = []
        if offerTerminal && offerLinks { buttons.append(ControlAskButton(id: "both", label: "Use agterm for both")) }
        if offerTerminal { buttons.append(ControlAskButton(id: "terminal", label: offerLinks ? "Default terminal only" : "Use as default terminal")) }
        if offerLinks { buttons.append(ControlAskButton(id: "links", label: offerTerminal ? "ssh:// links only" : "Open ssh:// links")) }
        // nothing left to offer (both on, or neither possible here): the step is done without a screen
        guard !buttons.isEmpty else {
            NativeApp.settings.lastOnboardingStep = OnboardingStep.system.rawValue
            NativeApp.saveSettings()
            continueOnboarding()
            return
        }
        buttons.append(ControlAskButton(id: "skip", label: "Not now"))
        var notes = ["You can change them later in Settings → SSH (ssh:// links) and Settings → System (default terminal)."]
        if offerLinks { notes.insert("Windows may ask once which app opens ssh:// links; pick agterm there.", at: 0) }
        if offerTerminal { notes.insert("Programs started as administrator keep their own console window.", at: 0) }
        var dialog = AppDialog(title: "agterm and Windows",
            message: """
            agterm can open console programs started outside a terminal (a .bat file, cmd from Run) as sessions, \
            and open ssh:// links in a new session running ssh.

            Default terminal: \(SettingsWindow.defaultTerminalText(terminal))
            ssh:// links: \(SettingsWindow.sshLinkStateText(links))

            \(notes.joined(separator: "\n"))
            """, buttons: buttons, defaultID: nil, cancelID: "skip")
        dialog.hasDefault = false
        present(dialog) { [weak self] answer in
            guard let choice = answer.buttonID else { return }
            NativeApp.settings.lastOnboardingStep = OnboardingStep.system.rawValue
            NativeApp.saveSettings()
            var results: [String] = []
            if isolated, choice != "skip" {
                results.append("Nothing is registered in isolated instances.")
            } else if offerTerminal, choice == "both" || choice == "terminal", !DefaultTerminal.register() {
                results.append("agterm could not become the default terminal: \(SettingsWindow.defaultTerminalText(DefaultTerminal.state))")
            }
            if !isolated, offerLinks, choice == "both" || choice == "links" {
                if !SshLinkHandler.register() {
                    results.append("agterm could not register for ssh:// links: \(SettingsWindow.sshLinkStateText(SshLinkHandler.state))")
                } else if case .registered = SshLinkHandler.state {
                    results.append(SettingsWindow.sshLinkStateText(SshLinkHandler.state))
                }
            }
            self?.finishWelcome(results.joined(separator: "\n\n"))
        }
    }

    private func showWelcome() {
        let firstRun = NativeApp.settings.lastOnboardingStep == 0
        let dialog = AppDialog(title: firstRun ? FirstRunWelcome.title : "Agent hooks and skill",
            message: """
            Status hooks update agent settings and shell profiles so the sidebar can show agent activity. \
            Codex runs new hooks only once you approve them: type /hooks in Codex.

            The skill copies instructions into agent skills folders so agents can control agterm with agtermctl. Your own same-named skill is preserved.

            You can install either later in Settings → Agent Status.
            """, buttons: [
                ControlAskButton(id: "both", label: "Install both"),
                ControlAskButton(id: "hooks", label: "Hooks only"),
                ControlAskButton(id: "skill", label: "Skill only"),
                ControlAskButton(id: "skip", label: "Skip"),
            ], defaultID: "both", cancelID: "skip")
        present(dialog) { [weak self] answer in
            guard let choice = answer.buttonID else { return }
            let hooks = choice == "both" || choice == "hooks"
            let skill = choice == "both" || choice == "skill"
            // Commit the choice and progress together before running either installer.
            let canInstallHooks = hooks && Keys.isolatedState == nil
            NativeApp.settings.installAgentHooks = canInstallHooks
            NativeApp.settings.lastOnboardingStep = OnboardingStep.agents.rawValue
            NativeApp.saveSettings()
            let outcome = skill ? installAgentSkill() : nil
            let message = outcome.map { $0.title + "\n" + $0.text } ?? ""
            if canInstallHooks {
                installAgentHooks(version: NativeApp.version) { [weak self] result in
                    self?.finishWelcome(message.isEmpty ? result : result + "\n\n" + message)
                }
            } else if hooks {
                self?.finishWelcome("Agent hooks are unavailable in isolated instances." + (skill ? "\n\n" + message : ""))
            } else {
                self?.finishWelcome(message)
            }
        }
    }

    private func finishWelcome(_ message: String) {
        if message.isEmpty {
            continueOnboarding()
        } else {
            present(.notice(message)) { [weak self] answer in
                if answer.buttonID != nil { self?.continueOnboarding() }
            }
        }
    }
}
