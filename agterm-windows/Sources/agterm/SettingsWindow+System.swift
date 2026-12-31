import AgtermWinKit
import Foundation
import NativeShim
import WinSDK

/// Settings ▸ SSH: `ssh://` links (#909), agterm as their handler, where their ssh runs, the OpenSSH Client and the
/// Windows SSH agent, with links to the guide; and Settings ▸ System: how agterm fits into Windows, agterm as its default
/// terminal (#908). Windows-only tabs; macOS has no equivalent.
extension SettingsWindow {
    /// sshRunners are the Run ssh in rows: Windows, each WSL distribution, each remote of remotes.conf, then a Docker
    /// container named in the field, last.
    var sshRunners: [SshRunner] {
        [.windows] + original.wslDistributions.map(SshRunner.wsl) + original.sshRemotes.map(SshRunner.remote) + [.docker("")]
    }

    func addSsh() {
        let general = original.general
        addCaption(L10n.t("settings.ssh.links"), 28, 48, 464)
        let packaged = SshLinkHandler.state == .packaged
        let links = add("BUTTON", L10n.t("settings.ssh.openLinks"), Self.toggle, 28, 72, 464, 22, id: Control.sshLinks.rawValue)
        check(links, packaged || original.sshLinks)
        if packaged { EnableWindow(links, false) }
        add("STATIC", Self.sshLinkStateText(SshLinkHandler.state), Int32(SS_NOPREFIX), 28, 98, 340, 36, id: Control.sshLinkState.rawValue)
        add("BUTTON", L10n.t("settings.ssh.defaultApps"), Self.push, 380, 100, 112, 26, id: Control.sshDefaultApps.rawValue)

        add("STATIC", L10n.t("settings.ssh.runIn"), 0, 28, 144, 240, 18)
        let runner = general.sshRunner
        let selected: Int = switch runner {
        case .windows: 0
        case .wsl, .remote: sshRunners.firstIndex(of: runner) ?? 0
        case .docker: sshRunners.count - 1
        }
        let combo = add("COMBOBOX", "", Self.dropList, 28, 164, 240, 200, id: Control.sshRunIn.rawValue)
        fill(combo, sshRunners.map(Self.runnerTitle), selected: selected)
        let container: String = if case .docker(let name) = runner { name } else { "" }
        let field = add("EDIT", container, Int32(ES_AUTOHSCROLL) | Self.tabStop, 280, 164, 212, 24, id: Control.sshContainer.rawValue,
                        exStyle: Int32(WS_EX_CLIENTEDGE))
        // the container field shows only for Docker, the one runner that needs a name typed
        ShowWindow(field, selected == sshRunners.count - 1 ? SW_SHOW : SW_HIDE)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 198, 340, 36, id: Control.sshClientState.rawValue)
        add("BUTTON", L10n.t("settings.ssh.installClient"), Self.push, 380, 200, 112, 26, id: Control.sshInstallClient.rawValue)
        add("BUTTON", L10n.t("settings.ssh.installGuide"), Self.push, 380, 230, 112, 26, id: Control.sshInstallGuide.rawValue)

        addCaption(L10n.t("settings.ssh.agent"), 28, 272, 464)
        check(add("BUTTON", L10n.t("settings.ssh.agentOffers"), Self.toggle, 28, 296, 464, 22,
                  id: Control.sshAgentOffers.rawValue), general.offersSshAgent)
        add("STATIC", "", Int32(SS_NOPREFIX), 28, 322, 340, 36, id: Control.sshAgentState.rawValue)
        add("BUTTON", L10n.t("settings.ssh.enableAgent"), Self.push, 380, 324, 112, 26, id: Control.sshEnableAgent.rawValue)
        add("BUTTON", L10n.t("settings.ssh.agentGuide"), Self.push, 380, 354, 112, 26, id: Control.sshAgentGuide.rawValue)
        // true in every state, also when Windows' own agent is not installed
        add("STATIC", L10n.t("settings.ssh.otherAgents"), Int32(SS_NOPREFIX),
            28, 366, 340, 54)
        refreshSshState()
    }

    func addSystem() {
        addCaption(L10n.t("settings.system.defaultTerminal"), 28, 48, 464)
        let state = DefaultTerminal.state
        let terminal = add("BUTTON", L10n.t("settings.system.defaultTerminalOn"), Self.toggle, 28, 72, 464, 22,
                           id: Control.defaultTerminal.rawValue)
        check(terminal, original.defaultTerminal)
        if !state.canChoose { EnableWindow(terminal, false) }
        add("STATIC", Self.defaultTerminalText(state), Int32(SS_NOPREFIX), 28, 98, 312, 52, id: Control.defaultTerminalState.rawValue)
        // wider than the other buttons, so its label keeps a margin; the right edge lines up with theirs
        add("BUTTON", L10n.t("settings.system.windowsSettings"), Self.push, 352, 100, 140, 26, id: Control.defaultTerminalSettings.rawValue)

        addCaption(L10n.t("settings.system.webPages"), 28, 166, 464)
        let pages = add("COMBOBOX", "", Self.dropList, 28, 190, 312, 200, id: Control.webPages.rawValue)
        fill(pages, Self.webPageChoices, selected: original.general.webPagesShared == true ? 1 : 0)
        add("BUTTON", L10n.t("settings.system.clearWebData"), Self.push, 352, 189, 140, 26, id: Control.webPagesClear.rawValue)
        add("STATIC", Self.webPagesText(shared: original.general.webPagesShared == true), Int32(SS_NOPREFIX), 28, 220, 464, 18,
            id: Control.webPagesState.rawValue)

        addCaption(L10n.t("settings.system.wslAgents"), 28, 262, 464)
        check(add("BUTTON", L10n.t("settings.system.wslAgentTarget"), Self.toggle, 28, 286, 464, 22, id: Control.wslAgentTarget.rawValue),
              original.general.wslAgentTarget == true)
        add("STATIC", L10n.t("settings.system.wslAgentHint"), Int32(SS_NOPREFIX), 28, 312, 464, 54)
    }

    static var webPageChoices: [String] { [L10n.t("value.webPages.separate"), L10n.t("value.webPages.shared")] }
    static func webPagesText(shared: Bool) -> String {
        shared ? L10n.t("settings.system.webPagesShared") : L10n.t("settings.system.webPagesSeparate")
    }
    /// runnerTitle names a Run ssh in row; SshRunner.label stays English for the log.
    static func runnerTitle(_ runner: SshRunner) -> String {
        switch runner {
        case .windows: L10n.t("value.sshRunner.windows")
        case .wsl(let name): L10n.t("value.sshRunner.wsl", ["name": name])
        case .docker: L10n.t("value.sshRunner.docker")
        case .remote(let name): L10n.t("value.sshRunner.remote", ["name": name])
        }
    }
    /// clearWebData empties the saved sign-ins (`browser.clear`); nil or the refusal to show.
    static var clearWebData: (@MainActor () async -> String?)?

    static func defaultTerminalText(_ state: DefaultTerminal.State) -> String {
        switch state {
        case .agterm: L10n.t("settings.system.terminalState.agterm")
        case .windows: L10n.t("settings.system.terminalState.windows")
        case .other: L10n.t("settings.system.terminalState.other")
        case .missing: L10n.t("settings.system.terminalState.missing")
        case .packaged: L10n.t("settings.system.terminalState.packaged")
        case .unsupported: L10n.t("settings.system.terminalState.unsupported")
        }
    }

    /// showSshContainer shows Run ssh in's container field only while SSH is up with Docker container picked.
    func showSshContainer() {
        guard let field = item(.sshContainer), let combo = item(.sshRunIn) else { return }
        ShowWindow(field, IsWindowVisible(combo) && row(.sshRunIn) == sshRunners.count - 1 ? SW_SHOW : SW_HIDE)
    }

    static func sshLinkStateText(_ state: SshLinkHandler.State) -> String {
        switch state {
        case .agterm: L10n.t("settings.ssh.linkState.agterm")
        case .registered(let other): L10n.t("settings.ssh.linkState.registered", ["program": other])
        case .off: L10n.t("settings.ssh.linkState.off")
        case .packaged: L10n.t("settings.ssh.linkState.packaged")
        }
    }

    /// refreshSshState reads the OpenSSH Client and the agent again, after an install or a turn-on.
    func refreshSshState() {
        Task { @MainActor [weak self] in
            let (ssh, agent) = await Task.detached(priority: .userInitiated) { () -> (String?, SshProbe.Agent?) in
                let ssh = SshProbe.windowsSsh()
                // the agent apart from the client: another program may serve its pipe without Windows' OpenSSH
                return (ssh, SshProbe.agent(ssh: ssh))
            }.value
            self?.showSshState(ssh: ssh, agent: agent)
        }
    }

    private func showSshState(ssh: String?, agent: SshProbe.Agent?) {
        let client = ssh.map { L10n.t("settings.ssh.client", ["version": $0]) } ?? L10n.t("settings.ssh.noClient")
        SetWindowTextW(item(.sshClientState), Array(client.utf16) + [0])
        EnableWindow(item(.sshInstallClient), ssh == nil ? true : false)
        let text = switch agent {
        case nil, .notInstalled?: L10n.t("settings.ssh.agentState.notInstalled")
        case .stopped?: L10n.t("settings.ssh.agentState.stopped")
        case .empty(let hasKey)?: hasKey ? L10n.t("settings.ssh.agentState.noKeyAdded") : L10n.t("settings.ssh.agentState.noKey")
        case .ready?: L10n.t("settings.ssh.agentState.ready")
        }
        SetWindowTextW(item(.sshAgentState), Array(text.utf16) + [0])
        EnableWindow(item(.sshEnableAgent), agent == .stopped ? true : false)
        // nothing to offer without an agent; the switch keeps its saved value (systemGeneral) until one is there
        let present = agent != nil && agent != .notInstalled
        if !present { check(item(.sshAgentOffers), original.general.offersSshAgent) }
        EnableWindow(item(.sshAgentOffers), present ? true : false)
    }

    /// systemGeneral puts the section's choices into `general`.
    func systemGeneral(_ general: inout GeneralSettings) {
        let runRow = row(.sshRunIn)
        var runner = sshRunners.indices.contains(runRow) ? sshRunners[runRow] : .windows
        if case .docker = runner {
            let name = text(.sshContainer).trimmingCharacters(in: .whitespaces)
            runner = SshRunner.isName(name) ? .docker(name) : .windows
        }
        general.sshRunIn = runner.stored
        // a disabled switch (no agent on this PC) keeps what was saved
        let offers = IsWindowEnabled(item(.sshAgentOffers)) ? checked(.sshAgentOffers) : original.general.offersSshAgent
        general.sshAgentOffers = offers ? nil : false
        general.webPagesShared = row(.webPages) == 1 ? true : nil
        general.wslAgentTarget = checked(.wslAgentTarget) ? true : nil
    }

    /// systemCommand answers SSH's and System's controls; false for another section's.
    func systemCommand(_ id: Int32, notification: Int32) -> Bool {
        switch id {
        case Control.sshRunIn.rawValue where notification == CBN_SELCHANGE:
            showSshContainer()
        case Control.sshDefaultApps.rawValue where notification == BN_CLICKED:
            SshLinkHandler.openDefaultApps()
        case Control.sshInstallClient.rawValue where notification == BN_CLICKED:
            runSshFix(SshTools.installClient)
        case Control.sshEnableAgent.rawValue where notification == BN_CLICKED:
            runSshFix(SshTools.enableAgent)
        case Control.defaultTerminalSettings.rawValue where notification == BN_CLICKED:
            DefaultTerminal.openWindowsSettings()
        case Control.sshInstallGuide.rawValue where notification == BN_CLICKED:
            NativeTerminal.openInBrowser(SshTools.guide + "#install")
        case Control.sshAgentGuide.rawValue where notification == BN_CLICKED:
            NativeTerminal.openInBrowser(SshTools.guide + "#agents")
        case Control.webPages.rawValue where notification == CBN_SELCHANGE:
            SetWindowTextW(item(.webPagesState), Array(Self.webPagesText(shared: row(.webPages) == 1).utf16) + [0])
        case Control.webPagesClear.rawValue where notification == BN_CLICKED:
            clearWebData()
        default: return false
        }
        return true
    }

    private func clearWebData() {
        guard let clear = Self.clearWebData else { return }
        EnableWindow(item(.webPagesClear), false)
        Task { @MainActor [weak self] in
            let refusal = await clear()
            guard let self else { return }
            EnableWindow(item(.webPagesClear), true)
            let text = refusal.map { "Not cleared: \($0)." } ?? L10n.t("settings.system.webDataCleared")
            SetWindowTextW(item(.webPagesState), Array(text.utf16) + [0])
        }
    }

    private func runSshFix(_ script: String) {
        Task { @MainActor [weak self] in
            _ = await SshProbe.runElevated(script)
            self?.refreshSshState()
        }
    }
}
